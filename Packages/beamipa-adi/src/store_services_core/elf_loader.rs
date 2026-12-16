use std::collections::HashMap;
use std::ffi::{c_char, c_void, CStr};
use std::fs;
use std::path::Path;

use super::posix_shims::{build_posix_hooks, pthread_stub_addr};

const ELF_MAGIC: [u8; 4] = [0x7F, b'E', b'L', b'F'];
const ELFCLASS64: u8 = 2;
const ELFDATA2LSB: u8 = 1;

const PT_LOAD: u32 = 1;
const PF_X: u32 = 1;
const PF_W: u32 = 2;
const PF_R: u32 = 4;

const SHT_STRTAB: u32 = 3;
const SHT_RELA: u32 = 4;
const SHT_DYNSYM: u32 = 11;
const SHT_GNU_HASH: u32 = 0x6FFF_FFF6;

#[cfg(target_arch = "aarch64")]
const EXPECTED_MACHINE: u16 = 183;
#[cfg(target_arch = "x86_64")]
const EXPECTED_MACHINE: u16 = 62;

#[cfg(target_os = "macos")]
extern "C" {
    fn sys_icache_invalidate(start: *mut c_void, len: usize);
}

#[cfg(target_os = "windows")]
mod win_mem {
    use std::ffi::c_void;

    const MEM_COMMIT: u32 = 0x1000;
    const MEM_RESERVE: u32 = 0x2000;
    const MEM_RELEASE: u32 = 0x8000;
    const PAGE_READONLY: u32 = 0x02;
    const PAGE_READWRITE: u32 = 0x04;
    const PAGE_EXECUTE_READ: u32 = 0x20;
    const PAGE_EXECUTE_READWRITE: u32 = 0x40;

    #[link(name = "kernel32")]
    extern "system" {
        fn VirtualAlloc(addr: *mut c_void, size: usize, alloc_type: u32, protect: u32) -> *mut c_void;
        fn VirtualProtect(addr: *mut c_void, size: usize, new_protect: u32, old_protect: *mut u32) -> i32;
        fn VirtualFree(addr: *mut c_void, size: usize, free_type: u32) -> i32;
    }

    pub unsafe fn alloc_rw(len: usize) -> Result<*mut u8, String> {
        let ptr = VirtualAlloc(std::ptr::null_mut(), len, MEM_COMMIT | MEM_RESERVE, PAGE_READWRITE);
        if ptr.is_null() {
            Err(format!("VirtualAlloc failed for {len} bytes: {}", std::io::Error::last_os_error()))
        } else {
            Ok(ptr as *mut u8)
        }
    }

    pub unsafe fn free(base: *mut u8) {
        let _ = VirtualFree(base as *mut c_void, 0, MEM_RELEASE);
    }

    pub unsafe fn protect_page(ptr: *mut c_void, len: usize, prot_bits: i32) -> Result<(), String> {
        let win_prot = match (prot_bits & 0x2 != 0, prot_bits & 0x4 != 0) {
            (true, true) => PAGE_EXECUTE_READWRITE,
            (false, true) => PAGE_EXECUTE_READ,
            (true, false) => PAGE_READWRITE,
            (false, false) => PAGE_READONLY,
        };
        let mut old: u32 = 0;
        if VirtualProtect(ptr, len, win_prot, &mut old) == 0 {
            Err(format!("VirtualProtect failed: {}", std::io::Error::last_os_error()))
        } else {
            Ok(())
        }
    }
}

#[derive(Debug, Clone, Copy)]
struct ProgramHeader64 {
    p_type: u32,
    p_flags: u32,
    p_offset: u64,
    p_vaddr: u64,
    p_filesz: u64,
    p_memsz: u64,
}

#[derive(Debug, Clone, Copy)]
struct SectionHeader64 {
    sh_name: u32,
    sh_type: u32,
    sh_offset: u64,
    sh_size: u64,
    sh_entsize: u64,
}

#[derive(Debug, Clone, Copy)]
struct DynSym64 {
    st_name: u32,
    st_shndx: u16,
    st_value: u64,
}

#[derive(Debug, Clone, Copy)]
struct Rela64 {
    r_offset: u64,
    r_info: u64,
    r_addend: i64,
}

#[derive(Debug)]
struct Span {
    offset: usize,
    size: usize,
}

pub struct LoadedElf {
    raw: Vec<u8>,
    map_base: *mut u8,
    map_len: usize,
    load_bias: usize,
    dynsym_span: Span,
    dynsym_entsize: usize,
    dynstr_span: Span,
    gnu_hash_span: Option<Span>,
}

unsafe impl Send for LoadedElf {}
unsafe impl Sync for LoadedElf {}

impl Drop for LoadedElf {
    fn drop(&mut self) {
        if !self.map_base.is_null() && self.map_len > 0 {
            unsafe {
                #[cfg(unix)]
                libc::munmap(self.map_base as *mut c_void, self.map_len);
                #[cfg(target_os = "windows")]
                win_mem::free(self.map_base);
            }
        }
    }
}

impl LoadedElf {
    pub fn load(path: &Path) -> Result<Self, String> {
        let raw = fs::read(path)
            .map_err(|e| format!("Failed reading ELF '{}': {e}", path.display()))?;
        Self::from_bytes(raw)
    }

    fn from_bytes(raw: Vec<u8>) -> Result<Self, String> {
        if raw.len() < 64 || raw[0..4] != ELF_MAGIC {
            return Err("Invalid ELF magic".to_string());
        }
        if raw[4] != ELFCLASS64 || raw[5] != ELFDATA2LSB {
            return Err("Only 64-bit little-endian ELF objects are supported".to_string());
        }
        let e_machine = read_u16(&raw, 18)?;
        if e_machine != EXPECTED_MACHINE {
            return Err(format!(
                "ELF architecture mismatch: expected e_machine={EXPECTED_MACHINE}, got {e_machine}"
            ));
        }

        let e_phoff = read_u64(&raw, 32)? as usize;
        let e_shoff = read_u64(&raw, 40)? as usize;
        let e_phentsize = read_u16(&raw, 54)? as usize;
        let e_phnum = read_u16(&raw, 56)? as usize;
        let e_shentsize = read_u16(&raw, 58)? as usize;
        let e_shnum = read_u16(&raw, 60)? as usize;
        let e_shstrndx = read_u16(&raw, 62)? as usize;

        let phdrs = parse_program_headers(&raw, e_phoff, e_phentsize, e_phnum)?;
        let shdrs = parse_section_headers(&raw, e_shoff, e_shentsize, e_shnum)?;

        let host_page = host_page_size();
        let (min_vaddr, max_vaddr, load_bias) = compute_memory_bounds(&phdrs, host_page)?;
        let alloc_start = align_down(min_vaddr, host_page);
        let alloc_end = align_up(max_vaddr, host_page);
        let map_len = align_up(alloc_end - alloc_start + load_bias, host_page);

        #[cfg(unix)]
        let map_base = unsafe {
            let ptr = libc::mmap(
                std::ptr::null_mut(),
                map_len,
                libc::PROT_READ | libc::PROT_WRITE,
                libc::MAP_PRIVATE | libc::MAP_ANON,
                -1,
                0,
            );
            if ptr == libc::MAP_FAILED {
                return Err(format!(
                    "mmap failed for {map_len} bytes: {}",
                    std::io::Error::last_os_error()
                ));
            }
            ptr as *mut u8
        };
        #[cfg(target_os = "windows")]
        let map_base = unsafe { win_mem::alloc_rw(map_len)? };

        let mut loaded = Self {
            raw,
            map_base,
            map_len,
            load_bias,
            dynsym_span: Span { offset: 0, size: 0 },
            dynsym_entsize: 24,
            dynstr_span: Span { offset: 0, size: 0 },
            gnu_hash_span: None,
        };

        let num_pages = map_len / host_page;
        let mut page_prots = vec![0i32; num_pages];

        for ph in phdrs.iter().filter(|p| p.p_type == PT_LOAD) {
            let vaddr = ph.p_vaddr as usize;
            let filesz = ph.p_filesz as usize;
            let memsz = ph.p_memsz as usize;
            let file_off = ph.p_offset as usize;
            if file_off.saturating_add(filesz) > loaded.raw.len() {
                return Err("ELF PT_LOAD segment out of file bounds".to_string());
            }
            if vaddr + load_bias + memsz > loaded.map_len {
                return Err("ELF PT_LOAD segment out of mapped bounds".to_string());
            }

            unsafe {
                std::ptr::copy_nonoverlapping(
                    loaded.raw[file_off..file_off + filesz].as_ptr(),
                    loaded.map_base.add(vaddr + load_bias),
                    filesz,
                );
            }

            let seg_start = align_down(vaddr + load_bias, host_page);
            let seg_end = align_up(vaddr + load_bias + memsz, host_page);
            let mut prot = 0x1; // read bit
            if ph.p_flags & PF_W != 0 {
                prot |= 0x2; // write bit
            }
            if ph.p_flags & PF_X != 0 {
                prot |= 0x4; // exec bit
            }
            let p_start = seg_start / host_page;
            let p_end = (seg_end / host_page).min(num_pages);
            for p in p_start..p_end {
                page_prots[p] |= prot;
            }
        }

        let shstr_span = shdrs
            .get(e_shstrndx)
            .map(|s| (s.sh_offset as usize, s.sh_size as usize));
        let mut rela_sections = Vec::new();

        for sh in &shdrs {
            match sh.sh_type {
                SHT_DYNSYM => {
                    loaded.dynsym_span = Span {
                        offset: sh.sh_offset as usize,
                        size: sh.sh_size as usize,
                    };
                    if sh.sh_entsize > 0 {
                        loaded.dynsym_entsize = sh.sh_entsize as usize;
                    }
                }
                SHT_STRTAB => {
                    if section_name(&loaded.raw, shstr_span, sh.sh_name) == Some(".dynstr") {
                        loaded.dynstr_span = Span {
                            offset: sh.sh_offset as usize,
                            size: sh.sh_size as usize,
                        };
                    }
                }
                SHT_GNU_HASH => {
                    loaded.gnu_hash_span = Some(Span {
                        offset: sh.sh_offset as usize,
                        size: sh.sh_size as usize,
                    });
                }
                SHT_RELA => {
                    rela_sections.push(Span {
                        offset: sh.sh_offset as usize,
                        size: sh.sh_size as usize,
                    });
                }
                _ => {}
            }
        }

        let hooks = build_posix_hooks();
        for span in rela_sections {
            loaded.apply_rela_section(&span, &hooks)?;
        }

        for (idx, prot) in page_prots.into_iter().enumerate() {
            if prot == 0 {
                continue;
            }
            unsafe {
                let page_ptr = loaded.map_base.add(idx * host_page) as *mut c_void;
                #[cfg(unix)]
                {
                    let mut posix_prot = libc::PROT_READ;
                    if prot & 0x2 != 0 {
                        posix_prot |= libc::PROT_WRITE;
                    }
                    if prot & 0x4 != 0 {
                        posix_prot |= libc::PROT_EXEC;
                    }
                    let rc = libc::mprotect(page_ptr, host_page, posix_prot);
                    if rc != 0 {
                        return Err(format!(
                            "mprotect failed at page {idx} (prot={posix_prot:#x}): {}",
                            std::io::Error::last_os_error()
                        ));
                    }
                }
                #[cfg(target_os = "windows")]
                {
                    win_mem::protect_page(page_ptr, host_page, prot)?;
                }
            }
        }

        #[cfg(target_os = "macos")]
        unsafe {
            sys_icache_invalidate(loaded.map_base as *mut c_void, loaded.map_len);
        }

        Ok(loaded)
    }

    pub fn get_symbol(&self, name: &str) -> Option<*const c_void> {
        let dynstr = self.dynstr_slice()?;
        if let Some(addr) = self.lookup_gnu_hash(name, dynstr) {
            return Some(addr);
        }
        let count = self.dynsym_count();
        for idx in 0..count {
            let sym = self.read_dynsym(idx)?;
            if sym.st_shndx == 0 || sym.st_value == 0 {
                continue;
            }
            if read_cstr(dynstr, sym.st_name as usize) == Some(name) {
                return Some(self.resolve_internal_addr(sym.st_value));
            }
        }
        None
    }

    fn resolve_internal_addr(&self, vaddr: u64) -> *const c_void {
        unsafe { self.map_base.add(vaddr as usize + self.load_bias) as *const c_void }
    }

    fn dynstr_slice(&self) -> Option<&[u8]> {
        let end = self.dynstr_span.offset.checked_add(self.dynstr_span.size)?;
        self.raw.get(self.dynstr_span.offset..end)
    }

    fn dynsym_count(&self) -> usize {
        if self.dynsym_entsize == 0 {
            0
        } else {
            self.dynsym_span.size / self.dynsym_entsize
        }
    }

    fn read_dynsym(&self, index: usize) -> Option<DynSym64> {
        let off = self.dynsym_span.offset.checked_add(index.checked_mul(self.dynsym_entsize)?)?;
        if off + 24 > self.raw.len() {
            return None;
        }
        Some(DynSym64 {
            st_name: read_u32(&self.raw, off).ok()?,
            st_shndx: read_u16(&self.raw, off + 6).ok()?,
            st_value: read_u64(&self.raw, off + 8).ok()?,
        })
    }

    fn lookup_gnu_hash(&self, symbol: &str, dynstr: &[u8]) -> Option<*const c_void> {
        let span = self.gnu_hash_span.as_ref()?;
        let data = self.raw.get(span.offset..span.offset + span.size)?;
        if data.len() < 16 {
            return None;
        }
        let nbuckets = read_u32(data, 0).ok()? as usize;
        let symindex = read_u32(data, 4).ok()? as usize;
        let maskwords = read_u32(data, 8).ok()? as usize;
        if nbuckets == 0 {
            return None;
        }

        let bloom_bytes = maskwords.checked_mul(std::mem::size_of::<usize>())?;
        let buckets_off = 16usize.checked_add(bloom_bytes)?;
        let chains_off = buckets_off.checked_add(nbuckets.checked_mul(4)?)?;
        if chains_off > data.len() {
            return None;
        }

        let target_hash = gnu_hash(symbol);
        let bucket_idx = (target_hash as usize) % nbuckets;
        let sym_start = read_u32(data, buckets_off + bucket_idx * 4).ok()? as usize;
        if sym_start < symindex {
            return None;
        }

        let mut cur_sym = sym_start;
        loop {
            let chain_pos = chains_off + (cur_sym - symindex) * 4;
            if chain_pos + 4 > data.len() {
                break;
            }
            let h2 = read_u32(data, chain_pos).ok()?;
            if (h2 & !1) == (target_hash & !1) {
                if let Some(sym) = self.read_dynsym(cur_sym) {
                    if sym.st_shndx != 0
                        && read_cstr(dynstr, sym.st_name as usize) == Some(symbol)
                    {
                        return Some(self.resolve_internal_addr(sym.st_value));
                    }
                }
            }
            if h2 & 1 != 0 {
                break;
            }
            cur_sym += 1;
        }
        None
    }

    fn apply_rela_section(
        &mut self,
        span: &Span,
        hooks: &HashMap<&'static str, usize>,
    ) -> Result<(), String> {
        let entry_size = 24;
        if span.offset.saturating_add(span.size) > self.raw.len() {
            return Err("ELF RELA section out of bounds".to_string());
        }
        let count = span.size / entry_size;
        let dynstr_off = self.dynstr_span.offset;
        let dynstr_end = dynstr_off + self.dynstr_span.size;
        let dynstr = self.raw.get(dynstr_off..dynstr_end).unwrap_or(&[]);

        for i in 0..count {
            let off = span.offset + i * entry_size;
            let rela = Rela64 {
                r_offset: read_u64(&self.raw, off)?,
                r_info: read_u64(&self.raw, off + 8)?,
                r_addend: read_i64(&self.raw, off + 16)?,
            };

            let r_type = (rela.r_info & 0xFFFF_FFFF) as u32;
            let r_sym = (rela.r_info >> 32) as usize;
            let patch_off = (rela.r_offset as usize).saturating_add(self.load_bias);
            if patch_off + 8 > self.map_len {
                return Err(format!("Relocation target {patch_off:#x} out of mapped bounds"));
            }

            if is_relative_reloc(r_type) {
                let target_val = (self.map_base as usize)
                    .wrapping_add(self.load_bias)
                    .wrapping_add(rela.r_addend as usize);
                unsafe {
                    (self.map_base.add(patch_off) as *mut usize).write_unaligned(target_val);
                }
            } else if is_symbol_reloc(r_type) {
                let sym = self
                    .read_dynsym(r_sym)
                    .ok_or_else(|| format!("Invalid dynsym index {r_sym}"))?;
                let sym_addr = if sym.st_shndx != 0 && sym.st_value != 0 {
                    self.resolve_internal_addr(sym.st_value) as usize
                } else {
                    let sym_name = read_cstr(dynstr, sym.st_name as usize).unwrap_or("");
                    resolve_external_symbol(sym_name, hooks)
                };
                let target_val = sym_addr.wrapping_add(rela.r_addend as usize);
                unsafe {
                    (self.map_base.add(patch_off) as *mut usize).write_unaligned(target_val);
                }
            } else {
                return Err(format!("Unsupported ELF relocation type: {r_type}"));
            }
        }
        Ok(())
    }
}

#[cfg(target_arch = "aarch64")]
fn is_relative_reloc(t: u32) -> bool {
    t == 1027
}
#[cfg(target_arch = "aarch64")]
fn is_symbol_reloc(t: u32) -> bool {
    matches!(t, 257 | 1025 | 1026)
}

#[cfg(target_arch = "x86_64")]
fn is_relative_reloc(t: u32) -> bool {
    t == 8
}
#[cfg(target_arch = "x86_64")]
fn is_symbol_reloc(t: u32) -> bool {
    matches!(t, 1 | 6 | 7)
}

fn resolve_external_symbol(name: &str, hooks: &HashMap<&'static str, usize>) -> usize {
    if let Some(&addr) = hooks.get(name) {
        return addr;
    }
    if name.starts_with("pthread_") {
        return pthread_stub_addr();
    }
    match name {
        "dlopen" => shim_dlopen as *const () as usize,
        "dlsym" => shim_dlsym as *const () as usize,
        "dlclose" => shim_dlclose as *const () as usize,
        _ => shim_unresolved_trap as *const () as usize,
    }
}

#[cfg(all(target_os = "windows", target_arch = "x86_64"))]
macro_rules! dl_shim_fns {
    ($(unsafe fn $name:ident($($arg:ident: $ty:ty),* $(,)?) $(-> $ret:ty)? $body:block)*) => {
        $(
            unsafe extern "sysv64" fn $name($($arg: $ty),*) $(-> $ret)? $body
        )*
    };
}
#[cfg(not(all(target_os = "windows", target_arch = "x86_64")))]
macro_rules! dl_shim_fns {
    ($(unsafe fn $name:ident($($arg:ident: $ty:ty),* $(,)?) $(-> $ret:ty)? $body:block)*) => {
        $(
            unsafe extern "C" fn $name($($arg: $ty),*) $(-> $ret)? $body
        )*
    };
}

dl_shim_fns! {
    unsafe fn shim_unresolved_trap() {
        panic!("Attempted to invoke unresolved external ELF symbol");
    }

    unsafe fn shim_dlopen(name: *const c_char, _flags: i32) -> *mut c_void {
        if name.is_null() {
            return std::ptr::null_mut();
        }
        let Ok(raw_path) = CStr::from_ptr(name).to_str() else {
            return std::ptr::null_mut();
        };
        let clean_path = raw_path.replace('\\', "/");
        match LoadedElf::load(Path::new(&clean_path)) {
            Ok(lib) => Box::into_raw(Box::new(lib)) as *mut c_void,
            Err(_) => std::ptr::null_mut(),
        }
    }

    unsafe fn shim_dlsym(handle: *mut LoadedElf, sym: *const c_char) -> *mut c_void {
        if handle.is_null() || sym.is_null() {
            return std::ptr::null_mut();
        }
        let Ok(sym_name) = CStr::from_ptr(sym).to_str() else {
            return std::ptr::null_mut();
        };
        (&*handle)
            .get_symbol(sym_name)
            .map(|p| p as *mut c_void)
            .unwrap_or(std::ptr::null_mut())
    }

    unsafe fn shim_dlclose(handle: *mut LoadedElf) -> i32 {
        if !handle.is_null() {
            drop(Box::from_raw(handle));
        }
        0
    }
}

pub fn gnu_hash(symbol: &str) -> u32 {
    let mut h: u32 = 5381;
    for &b in symbol.as_bytes() {
        h = (h << 5).wrapping_add(h).wrapping_add(b as u32);
    }
    h
}

fn host_page_size() -> usize {
    #[cfg(unix)]
    unsafe {
        let p = libc::sysconf(libc::_SC_PAGESIZE);
        if p > 0 {
            return p as usize;
        }
    }
    4096
}

fn align_down(val: usize, align: usize) -> usize {
    val & !(align - 1)
}

fn align_up(val: usize, align: usize) -> usize {
    (val + align - 1) & !(align - 1)
}

fn compute_memory_bounds(
    phdrs: &[ProgramHeader64],
    host_page: usize,
) -> Result<(usize, usize, usize), String> {
    let mut min_vaddr = usize::MAX;
    let mut max_vaddr = 0usize;
    let mut bias = 0usize;
    let mut prev_prot = 0u32;

    for ph in phdrs.iter().filter(|p| p.p_type == PT_LOAD) {
        let vaddr = ph.p_vaddr as usize;
        let seg_start = align_down(vaddr, host_page);
        let seg_end = align_up(vaddr + ph.p_memsz as usize, host_page);
        let seg_wx = ph.p_flags & (PF_W | PF_X);
        let wx_conflict = (prev_prot & PF_X != 0 && seg_wx & PF_W != 0)
            || (prev_prot & PF_W != 0 && seg_wx & PF_X != 0);

        if bias == 0 && max_vaddr > 0 && align_up(max_vaddr, host_page) > seg_start && wx_conflict {
            bias = align_up(vaddr, host_page) - vaddr;
        }
        prev_prot = ph.p_flags & (PF_R | PF_W | PF_X);
        min_vaddr = min_vaddr.min(seg_start);
        max_vaddr = max_vaddr.max(seg_end);
    }

    if min_vaddr == usize::MAX {
        return Err("No PT_LOAD segments found in ELF".to_string());
    }
    Ok((min_vaddr, max_vaddr, bias))
}

fn parse_program_headers(
    raw: &[u8],
    phoff: usize,
    entsize: usize,
    phnum: usize,
) -> Result<Vec<ProgramHeader64>, String> {
    let mut out = Vec::with_capacity(phnum);
    for i in 0..phnum {
        let off = phoff + i * entsize;
        out.push(ProgramHeader64 {
            p_type: read_u32(raw, off)?,
            p_flags: read_u32(raw, off + 4)?,
            p_offset: read_u64(raw, off + 8)?,
            p_vaddr: read_u64(raw, off + 16)?,
            p_filesz: read_u64(raw, off + 32)?,
            p_memsz: read_u64(raw, off + 40)?,
        });
    }
    Ok(out)
}

fn parse_section_headers(
    raw: &[u8],
    shoff: usize,
    entsize: usize,
    shnum: usize,
) -> Result<Vec<SectionHeader64>, String> {
    let mut out = Vec::with_capacity(shnum);
    for i in 0..shnum {
        let off = shoff + i * entsize;
        out.push(SectionHeader64 {
            sh_name: read_u32(raw, off)?,
            sh_type: read_u32(raw, off + 4)?,
            sh_offset: read_u64(raw, off + 24)?,
            sh_size: read_u64(raw, off + 32)?,
            sh_entsize: read_u64(raw, off + 56)?,
        });
    }
    Ok(out)
}

fn section_name<'a>(raw: &'a [u8], shstr_span: Option<(usize, usize)>, idx: u32) -> Option<&'a str> {
    let (off, sz) = shstr_span?;
    let table = raw.get(off..off + sz)?;
    read_cstr(table, idx as usize)
}

fn read_cstr(slice: &[u8], offset: usize) -> Option<&str> {
    let tail = slice.get(offset..)?;
    let end = tail.iter().position(|&b| b == 0)?;
    std::str::from_utf8(&tail[..end]).ok()
}

fn read_u16(raw: &[u8], off: usize) -> Result<u16, String> {
    let b: [u8; 2] = raw
        .get(off..off + 2)
        .ok_or_else(|| "Unexpected EOF reading ELF u16".to_string())?
        .try_into()
        .unwrap();
    Ok(u16::from_le_bytes(b))
}

fn read_u32(raw: &[u8], off: usize) -> Result<u32, String> {
    let b: [u8; 4] = raw
        .get(off..off + 4)
        .ok_or_else(|| "Unexpected EOF reading ELF u32".to_string())?
        .try_into()
        .unwrap();
    Ok(u32::from_le_bytes(b))
}

fn read_u64(raw: &[u8], off: usize) -> Result<u64, String> {
    let b: [u8; 8] = raw
        .get(off..off + 8)
        .ok_or_else(|| "Unexpected EOF reading ELF u64".to_string())?
        .try_into()
        .unwrap();
    Ok(u64::from_le_bytes(b))
}

fn read_i64(raw: &[u8], off: usize) -> Result<i64, String> {
    let b: [u8; 8] = raw
        .get(off..off + 8)
        .ok_or_else(|| "Unexpected EOF reading ELF i64".to_string())?
        .try_into()
        .unwrap();
    Ok(i64::from_le_bytes(b))
}

#[cfg(test)]
mod tests {
    use super::gnu_hash;

    #[test]
    fn gnu_hash_matches_spec() {
        assert_eq!(gnu_hash(""), 0x0000_1505);
        assert_eq!(gnu_hash("printf"), 0x156b_2bb8);
        assert_eq!(gnu_hash("exit"), 0x7c96_7e3f);
    }
}
