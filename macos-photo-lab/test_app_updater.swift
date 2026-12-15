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
        print("App updater release selection and checksum tests passed")
    }
}
