import BeamIPACore
import Foundation
import Testing

@Suite("Password Import & CSV Parsing")
struct PasswordImportTests {
    @Test("Parses Apple Passwords CSV with quoted fields and prioritizes Apple accounts")
    func parseApplePasswordsCSV() throws {
        let csv = """
        Title,URL,Username,Password,Notes,OTPAuth
        GitHub,https://github.com,devuser,"p@ss,with""quotes",dev account,
        Apple Account,https://account.apple.com,user@icloud.com,super-secret-pw,"personal, id",
        """

        let entries = try PasswordImportSupport.parseCSV(csv)
        #expect(entries.count == 2)
        #expect(entries[0].username == "user@icloud.com")
        #expect(entries[0].password == "super-secret-pw")
        #expect(entries[0].isAppleAccountCandidate)
        #expect(entries[1].username == "devuser")
        #expect(entries[1].password == "p@ss,with\"quotes")
    }

    @Test("Parses Bitwarden/Chrome style CSV columns")
    func parseAlternateCSVHeaders() throws {
        let csv = "name,login_uri,login_username,login_password\r\niCloud,https://icloud.com,me@me.com,pass123\r\n"
        let entries = try PasswordImportSupport.parseCSV(csv)
        #expect(entries.count == 1)
        #expect(entries[0].title == "iCloud")
        #expect(entries[0].username == "me@me.com")
        #expect(entries[0].password == "pass123")
        #expect(entries[0].isAppleAccountCandidate)
    }
}
