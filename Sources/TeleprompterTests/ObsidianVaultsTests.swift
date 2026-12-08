import Foundation
import TeleprompterCore

func obsidianVaultsTests() {
    suite("ObsidianVaults") {
        let json = Data(#"""
        {"vaults":{
          "a":{"path":"/Users/me/Vaults/agent-vault","ts":1796309425248},
          "b":{"path":"/Users/me/OneDrive/Eugene's vault","ts":1783326102306,"open":true}},
         "cli":true}
        """#.utf8)
        let vaults = ObsidianVaults.parse(json)
        expectEqual(vaults.map(\.name), ["Eugene's vault", "agent-vault"], "the open vault first")
        expectEqual(vaults.first?.path, "/Users/me/OneDrive/Eugene's vault")

        let noOpen = ObsidianVaults.parse(Data(#"""
        {"vaults":{"a":{"path":"/v/old","ts":1},"b":{"path":"/v/new","ts":3},"c":{"path":"/v/mid","ts":2}}}
        """#.utf8))
        expectEqual(noOpen.map(\.name), ["new", "mid", "old"], "no open vault: most recently used first")

        let twoOpen = ObsidianVaults.parse(Data(#"""
        {"vaults":{"a":{"path":"/v/old","ts":1,"open":true},"b":{"path":"/v/new","ts":3},
                   "c":{"path":"/v/mid","ts":2,"open":true}}}
        """#.utf8))
        expectEqual(twoOpen.map(\.name), ["mid", "old", "new"], "open vaults first, each group by recency")
        expectEqual(ObsidianVaults.parse(Data("nope".utf8)), [])

        let url = ObsidianVaults.openURL(vaultPath: "/Users/me/OneDrive/Eugene's vault",
                                         notePath: "Projects/Q4 plan & risks.md")
        expectEqual(url?.absoluteString,
                    "obsidian://open?vault=Eugene%27s%20vault&file=Projects/Q4%20plan%20%26%20risks")
        // "+" would read as a space; "=", "#", "?" and non-ASCII are escaped too.
        expectEqual(ObsidianVaults.openURL(vaultPath: "/v/My+Vault", notePath: "C++ notes.md")?.absoluteString,
                    "obsidian://open?vault=My%2BVault&file=C%2B%2B%20notes")
        expectEqual(ObsidianVaults.openURL(vaultPath: "/v/x", notePath: "a=b#c?d é.md")?.absoluteString,
                    "obsidian://open?vault=x&file=a%3Db%23c%3Fd%20%C3%A9")
    }
}
