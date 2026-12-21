import Foundation

@main struct Test {
    static func main() throws {
        let dmg = UpdateRelease.Asset(name: "StorageSaverStudio-1.10.0-macos-arm64.dmg", size: 123)
        let sums = UpdateRelease.Asset(name: "SHA256SUMS.txt", size: 100)
        func release(_ tag: String = "v1.10.0", draft: Bool = false, prerelease: Bool = false,
                     assets: [UpdateRelease.Asset] = []) -> UpdateRelease {
            UpdateRelease(tagName: tag, isDraft: draft, isPrerelease: prerelease,
                          assets: assets.isEmpty ? [dmg, sums] : assets)
        }
        precondition(release().installer(current: "1.9.9", architecture: "arm64")?.name == dmg.name)
        precondition(release().installer(current: "1.10.0", architecture: "arm64") == nil)
        precondition(release().installer(current: "2.0.0", architecture: "arm64") == nil)
        precondition(release().installer(current: "1.9.9", architecture: "x86_64") == nil)
        precondition(release(draft: true).installer(current: "1.0.0", architecture: "arm64") == nil)
        precondition(release(prerelease: true).installer(current: "1.0.0", architecture: "arm64") == nil)
        precondition(release(assets: [dmg]).installer(current: "1.0.0", architecture: "arm64") == nil)
        precondition(UpdateRelease.version("1.2.3-beta") == nil)
        precondition(UpdateRelease.version("1..2") == nil)
        func manual(_ installed: String, tag: String = "v1.10.0", draft: Bool = false,
                    prerelease: Bool = false, status: Int = 200) -> ReleaseCheck {
            // The public API uses snake case. This path doesn't require a compatible DMG.
            let data = Data(#"{"tag_name":"\#(tag)","draft":\#(draft),"prerelease":\#(prerelease)}"#.utf8)
            return ReleaseCheck.result(data: data, status: status, installed: installed)
        }
        precondition(manual("1.9.9") == .available("1.10.0"))
        precondition(manual("1.10.0") == .current("1.10.0"))
        precondition(manual("2.0.0") == .current("2.0.0"))
        precondition(manual("1.9.9", draft: true) == .failed("1.9.9"))
        precondition(manual("1.9.9", prerelease: true) == .failed("1.9.9"))
        precondition(manual("1.9.9", tag: "v1.10.0-beta") == .failed("1.9.9"))
        precondition(manual("1.9.9", tag: "v1.10.0/extra") == .failed("1.9.9"))
        precondition(manual("1.9.9", status: 403) == .failed("1.9.9"))
        precondition(ReleaseCheck.result(data: Data(), status: 200, installed: "1.9.9") == .failed("1.9.9"))
        precondition(ReleaseCheck.changelog("1.10.0").absoluteString ==
                     "https://github.com/guerrerocarlos/storage-saver-studio/releases/tag/v1.10.0")
        let digest = String(repeating: "A", count: 64)
        precondition(UpdateRelease.checksum("\(digest)  \(dmg.name)\n", filename: dmg.name) == digest.lowercased())
        precondition(UpdateRelease.checksum("\(digest)  wrong.dmg", filename: dmg.name) == nil)
        precondition(UpdateRelease.checksum("bad  \(dmg.name)", filename: dmg.name) == nil)
        let formula = "  version \"1.10.0\"\n  version_scheme 1"
        precondition(HomebrewUpdate.availableVersion(current: "1.9.9", formula: formula) == "1.10.0")
        precondition(HomebrewUpdate.availableVersion(current: "1.10.0", formula: formula) == nil)
        precondition(HomebrewUpdate.availableVersion(current: "2.0.0", formula: formula) == nil)
        precondition(HomebrewUpdate.availableVersion(current: "1.9.9", formula: "version \"1.10.0-beta\"") == nil)
        precondition(HomebrewUpdate.availableVersion(current: "1.9.9", formula: "version_scheme 1") == nil)
        print("Version checks, release links, installer selection and checksum tests passed")
    }
}
