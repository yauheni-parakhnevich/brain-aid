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
        expectEqual(vaults.map(\.name), ["agent-vault", "Eugene's vault"], "most recently used first")
        expectEqual(vaults.last?.path, "/Users/me/OneDrive/Eugene's vault")
        expectEqual(ObsidianVaults.parse(Data("nope".utf8)), [])

        let url = ObsidianVaults.openURL(vaultPath: "/Users/me/OneDrive/Eugene's vault",
                                         notePath: "Projects/Q4 plan & risks.md")
        expectEqual(url?.absoluteString,
                    "obsidian://open?vault=Eugene's%20vault&file=Projects/Q4%20plan%20%26%20risks")
    }
}
