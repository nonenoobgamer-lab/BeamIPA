use std::cell::Cell;
use std::collections::HashMap;
use std::ffi::c_char;

#[cfg(target_os = "macos")]
use libc::{
    chmod, close, free, fstat as host_fstat, ftruncate, gettimeofday as host_gettimeofday,
    lstat as host_lstat, malloc, mkdir, open as host_open, read, stat as host_stat, strncpy,
    timeval as host_timeval, umask, write, O_APPEND, O_CREAT, O_RDONLY, O_RDWR, O_TRUNC,
    O_WRONLY,
};

#[cfg(target_os = "windows")]
use libc::{O_APPEND, O_CREAT, O_RDONLY, O_RDWR, O_TRUNC, O_WRONLY};

thread_local! {
    static BIONIC_ERRNO: Cell<i32> = const { Cell::new(0) };
}

#[repr(C)]
pub struct BionicTimeval {
    pub tv_sec: i64,
    pub tv_usec: i64,
}

#[cfg(target_arch = "x86_64")]
#[repr(C)]
pub struct BionicStat {
    pub st_dev: u64,
    pub st_ino: u64,
    pub st_nlink: u64,
    pub st_mode: u32,
    pub st_uid: u32,
    pub st_gid: u32,
    pub __pad0: i32,
    pub st_rdev: u64,
    pub st_size: i64,
    pub st_blksize: i64,
    pub st_blocks: i64,
    pub st_atime: i64,
    pub st_atime_nsec: i64,
    pub st_mtime: i64,
    pub st_mtime_nsec: i64,
    pub st_ctime: i64,
    pub st_ctime_nsec: i64,
    pub __unused: [i64; 3],
}

#[cfg(target_arch = "aarch64")]
#[repr(C)]
pub struct BionicStat {
    pub st_dev: u64,
    pub st_ino: u64,
    pub st_mode: u32,
    pub st_nlink: u32,
    pub st_uid: u32,
    pub st_gid: u32,
    pub st_rdev: u64,
    pub __pad1: u64,
    pub st_size: i64,
    pub st_blksize: i32,
    pub __pad2: i32,
    pub st_blocks: i64,
    pub st_atime: i64,
    pub st_atime_nsec: i64,
    pub st_mtime: i64,
    pub st_mtime_nsec: i64,
    pub st_ctime: i64,
    pub st_ctime_nsec: i64,
    pub __unused: [i32; 2],
}

#[cfg(all(target_os = "windows", target_arch = "x86_64"))]
macro_rules! bionic_fns {
    ($(unsafe fn $name:ident($($arg:ident: $ty:ty),* $(,)?) $(-> $ret:ty)? $body:block)*) => {
        $(
            unsafe extern "sysv64" fn $name($($arg: $ty),*) $(-> $ret)? $body
        )*
    };
}

#[cfg(not(all(target_os = "windows", target_arch = "x86_64")))]
macro_rules! bionic_fns {
    ($(unsafe fn $name:ident($($arg:ident: $ty:ty),* $(,)?) $(-> $ret:ty)? $body:block)*) => {
        $(
            unsafe extern "C" fn $name($($arg: $ty),*) $(-> $ret)? $body
        )*
    };
}

bionic_fns! {
    unsafe fn shim_errno() -> *mut i32 {
        let err = std::io::Error::last_os_error().raw_os_error().unwrap_or(0);
        BIONIC_ERRNO.with(|cell| {
            cell.set(err);
            cell.as_ptr()
        })
    }

    unsafe fn shim_system_property_get(_name: *const c_char, value: *mut c_char) -> i32 {
        if !value.is_null() {
            *value = b'0' as c_char;
            *value.add(1) = 0;
        }
        1
    }

    unsafe fn shim_arc4random() -> u32 {
        rand::random::<u32>()
    }

    unsafe fn shim_pthread_noop() -> i32 {
        0
    }

    unsafe fn shim_cxa_noop() -> i32 {
        0
    }
}

#[cfg(target_os = "macos")]
fn convert_stat(st: &host_stat) -> BionicStat {
    #[cfg(target_arch = "x86_64")]
    {
        BionicStat {
            st_dev: st.st_dev as u64,
            st_ino: st.st_ino as u64,
            st_nlink: st.st_nlink as u64,
            st_mode: st.st_mode as u32,
            st_uid: st.st_uid as u32,
            st_gid: st.st_gid as u32,
            __pad0: 0,
            st_rdev: st.st_rdev as u64,
            st_size: st.st_size as i64,
            st_blksize: st.st_blksize as i64,
            st_blocks: st.st_blocks as i64,
            st_atime: st.st_atime as i64,
            st_atime_nsec: st.st_atime_nsec as i64,
            st_mtime: st.st_mtime as i64,
            st_mtime_nsec: st.st_mtime_nsec as i64,
            st_ctime: st.st_ctime as i64,
            st_ctime_nsec: st.st_ctime_nsec as i64,
            __unused: [0; 3],
        }
    }
    #[cfg(target_arch = "aarch64")]
    {
        BionicStat {
            st_dev: st.st_dev as u64,
            st_ino: st.st_ino as u64,
            st_mode: st.st_mode as u32,
            st_nlink: st.st_nlink as u32,
            st_uid: st.st_uid as u32,
            st_gid: st.st_gid as u32,
            st_rdev: st.st_rdev as u64,
            __pad1: 0,
            st_size: st.st_size as i64,
            st_blksize: st.st_blksize as i32,
            __pad2: 0,
            st_blocks: st.st_blocks as i64,
            st_atime: st.st_atime as i64,
            st_atime_nsec: st.st_atime_nsec as i64,
            st_mtime: st.st_mtime as i64,
            st_mtime_nsec: st.st_mtime_nsec as i64,
            st_ctime: st.st_ctime as i64,
            st_ctime_nsec: st.st_ctime_nsec as i64,
            __unused: [0; 2],
        }
    }
}

#[cfg(target_os = "macos")]
bionic_fns! {
    unsafe fn shim_gettimeofday(tv: *mut BionicTimeval, tz: *mut libc::c_void) -> libc::c_int {
        let mut native_tv: host_timeval = std::mem::zeroed();
        let rc = host_gettimeofday(&mut native_tv, tz as *mut _);
        if rc == 0 && !tv.is_null() {
            (*tv).tv_sec = native_tv.tv_sec as i64;
            (*tv).tv_usec = native_tv.tv_usec as i64;
        }
        rc
    }

    unsafe fn shim_lstat(path: *const c_char, buf: *mut BionicStat) -> libc::c_int {
        let mut st: host_stat = std::mem::zeroed();
        let rc = host_lstat(path, &mut st);
        if rc == 0 && !buf.is_null() {
            *buf = convert_stat(&st);
        }
        rc
    }

    unsafe fn shim_fstat(fd: libc::c_int, buf: *mut BionicStat) -> libc::c_int {
        let mut st: host_stat = std::mem::zeroed();
        let rc = host_fstat(fd, &mut st);
        if rc == 0 && !buf.is_null() {
            *buf = convert_stat(&st);
        }
        rc
    }

    unsafe fn shim_open(path: *const c_char, bionic_flags: libc::c_int, mode: libc::c_uint) -> libc::c_int {
        let mut flags = match bionic_flags & 0o3 {
            0o1 => O_WRONLY,
            0o2 => O_RDWR,
            _ => O_RDONLY,
        };
        if bionic_flags & 0o100 != 0 {
            flags |= O_CREAT;
        }
        if bionic_flags & 0o1000 != 0 {
            flags |= O_TRUNC;
        }
        if bionic_flags & 0o2000 != 0 {
            flags |= O_APPEND;
        }
        let effective_mode = if mode == 0 { 0o644 } else { mode };
        host_open(path, flags, effective_mode)
    }
}

#[cfg(target_os = "windows")]
mod win_shims {
    use super::*;
    use std::ffi::{CStr, CString};

    #[link(name = "ucrt")]
    extern "C" {
        fn _timespec64_get(ts: *mut libc::timespec, base: libc::c_int) -> libc::c_int;
        fn _chsize_s(fd: libc::c_int, size: i64) -> libc::c_int;
    }

    unsafe fn to_win_cstring(path: *const c_char) -> Option<CString> {
        if path.is_null() {
            return None;
        }
        let raw = CStr::from_ptr(path).to_str().ok()?;
        let normalized = raw.replace('/', "\\");
        let trimmed = normalized.trim_start_matches("\\\\?\\");
        CString::new(trimmed).ok()
    }

    fn convert_win_stat(st: &libc::stat) -> BionicStat {
        let mut mode: u32 = 0o555;
        if st.st_mode & 0o200 != 0 {
            mode |= 0o200;
        }
        if st.st_mode & 0x4000 != 0 {
            mode |= 0o40000;
        }
        BionicStat {
            st_dev: st.st_dev as u64,
            st_ino: st.st_ino as u64,
            st_nlink: st.st_nlink as u64,
            st_mode: mode,
            st_uid: st.st_uid as u32,
            st_gid: st.st_gid as u32,
            __pad0: 0,
            st_rdev: st.st_rdev as u64,
            st_size: st.st_size as i64,
            st_blksize: 4096,
            st_blocks: (st.st_size as i64 + 511) / 512,
            st_atime: st.st_atime as i64,
            st_atime_nsec: 0,
            st_mtime: st.st_mtime as i64,
            st_mtime_nsec: 0,
            st_ctime: st.st_ctime as i64,
            st_ctime_nsec: 0,
            __unused: [0; 3],
        }
    }

    bionic_fns! {
        unsafe fn win_umask(_mask: libc::c_int) -> libc::c_int {
            0
        }

        unsafe fn win_ftruncate(fd: libc::c_int, length: i64) -> libc::c_int {
            if _chsize_s(fd, length) == 0 { 0 } else { -1 }
        }

        unsafe fn win_gettimeofday(tv: *mut BionicTimeval, _tz: *mut libc::c_void) -> libc::c_int {
            let mut ts: libc::timespec = std::mem::zeroed();
            let rc = _timespec64_get(&mut ts, 1);
            if rc != 0 && !tv.is_null() {
                (*tv).tv_sec = ts.tv_sec as i64;
                (*tv).tv_usec = (ts.tv_nsec / 1000) as i64;
                0
            } else {
                -1
            }
        }

        unsafe fn win_lstat(path: *const c_char, buf: *mut BionicStat) -> libc::c_int {
            let Some(cpath) = to_win_cstring(path) else {
                return -1;
            };
            let mut st: libc::stat = std::mem::zeroed();
            let rc = libc::stat(cpath.as_ptr(), &mut st);
            if rc == 0 && !buf.is_null() {
                *buf = convert_win_stat(&st);
            }
            rc
        }

        unsafe fn win_fstat(fd: libc::c_int, buf: *mut BionicStat) -> libc::c_int {
            let mut st: libc::stat = std::mem::zeroed();
            let rc = libc::fstat(fd, &mut st);
            if rc == 0 && !buf.is_null() {
                *buf = convert_win_stat(&st);
            }
            rc
        }

        unsafe fn win_malloc(size: libc::size_t) -> *mut libc::c_void {
            libc::malloc(size)
        }

        unsafe fn win_free(ptr: *mut libc::c_void) {
            libc::free(ptr)
        }

        unsafe fn win_strncpy(dst: *mut c_char, src: *const c_char, n: libc::size_t) -> *mut c_char {
            libc::strncpy(dst, src, n)
        }

        unsafe fn win_chmod(path: *const c_char, mode: libc::c_int) -> libc::c_int {
            let Some(cpath) = to_win_cstring(path) else {
                return -1;
            };
            libc::chmod(cpath.as_ptr(), mode)
        }

        unsafe fn win_mkdir(path: *const c_char, _mode: libc::c_int) -> libc::c_int {
            let Some(cpath) = to_win_cstring(path) else {
                return -1;
            };
            libc::mkdir(cpath.as_ptr())
        }

        unsafe fn win_open(path: *const c_char, bionic_flags: libc::c_int, _mode: libc::c_uint) -> libc::c_int {
            let Some(cpath) = to_win_cstring(path) else {
                return -1;
            };
            let mut flags = 0x8000; // _O_BINARY
            flags |= match bionic_flags & 0o3 {
                0o1 => O_WRONLY,
                0o2 => O_RDWR,
                _ => O_RDONLY,
            };
            if bionic_flags & 0o100 != 0 {
                flags |= O_CREAT;
            }
            if bionic_flags & 0o1000 != 0 {
                flags |= O_TRUNC;
            }
            if bionic_flags & 0o2000 != 0 {
                flags |= O_APPEND;
            }
            libc::open(cpath.as_ptr(), flags, 0o600)
        }

        unsafe fn win_close(fd: libc::c_int) -> libc::c_int {
            libc::close(fd)
        }

        unsafe fn win_read(fd: libc::c_int, buf: *mut libc::c_void, count: libc::c_uint) -> libc::c_int {
            libc::read(fd, buf, count)
        }

        unsafe fn win_write(fd: libc::c_int, buf: *const libc::c_void, count: libc::c_uint) -> libc::c_int {
            libc::write(fd, buf, count)
        }
    }

    pub fn insert_hooks(map: &mut HashMap<&'static str, usize>) {
        map.insert("chmod", win_chmod as *const () as usize);
        map.insert("close", win_close as *const () as usize);
        map.insert("free", win_free as *const () as usize);
        map.insert("fstat", win_fstat as *const () as usize);
        map.insert("ftruncate", win_ftruncate as *const () as usize);
        map.insert("gettimeofday", win_gettimeofday as *const () as usize);
        map.insert("lstat", win_lstat as *const () as usize);
        map.insert("malloc", win_malloc as *const () as usize);
        map.insert("mkdir", win_mkdir as *const () as usize);
        map.insert("open", win_open as *const () as usize);
        map.insert("read", win_read as *const () as usize);
        map.insert("strncpy", win_strncpy as *const () as usize);
        map.insert("umask", win_umask as *const () as usize);
        map.insert("write", win_write as *const () as usize);
    }
}

pub fn build_posix_hooks() -> HashMap<&'static str, usize> {
    let mut map = HashMap::new();
    map.insert("__errno", shim_errno as *const () as usize);
    map.insert("__system_property_get", shim_system_property_get as *const () as usize);
    map.insert("arc4random", shim_arc4random as *const () as usize);
    map.insert("__cxa_atexit", shim_cxa_noop as *const () as usize);
    map.insert("__cxa_finalize", shim_cxa_noop as *const () as usize);

    #[cfg(target_os = "macos")]
    {
        map.insert("chmod", chmod as *const () as usize);
        map.insert("close", close as *const () as usize);
        map.insert("free", free as *const () as usize);
        map.insert("fstat", shim_fstat as *const () as usize);
        map.insert("ftruncate", ftruncate as *const () as usize);
        map.insert("gettimeofday", shim_gettimeofday as *const () as usize);
        map.insert("lstat", shim_lstat as *const () as usize);
        map.insert("malloc", malloc as *const () as usize);
        map.insert("mkdir", mkdir as *const () as usize);
        map.insert("open", shim_open as *const () as usize);
        map.insert("read", read as *const () as usize);
        map.insert("strncpy", strncpy as *const () as usize);
        map.insert("umask", umask as *const () as usize);
        map.insert("write", write as *const () as usize);
    }

    #[cfg(target_os = "windows")]
    win_shims::insert_hooks(&mut map);

    map
}

pub fn pthread_stub_addr() -> usize {
    shim_pthread_noop as *const () as usize
}
