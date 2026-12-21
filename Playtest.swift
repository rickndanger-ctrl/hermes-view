import Foundation
import AppKit

@MainActor extension Studio {
    func testGame(){
        guard let game,ready,!testing else{return}
        let remote=mini
        let dir=rootURL.appendingPathComponent(game.path).deletingLastPathComponent().path
        let w=terminal.win
        w?.level = .normal
        defer{w?.level=pinned ? .floating:.normal}
        let a=NSAlert()
        a.messageText="Test a copy on this Mac?"
        a.informativeText=(remote ? "Copy this game from \(ObserverFiles.remoteHostLabel). If needed, cache its signed Godot runtime (about 337 MB). ":"")+"Godot will import and run the copy in a separate window. Game scripts run with your account’s permissions. Only test projects you trust.\n\n"+dir
        a.addButton(withTitle:"Test copy");a.addButton(withTitle:"Cancel")
        guard a.runModal() == .alertFirstButtonReturn else{return}
        let generation=rev
        testing=true;testNote="Preparing a separate copy in Godot…"
        Task {
            let status=await Task.detached(priority:.utility) {
                let process=Process(),output=Pipe()
                process.executableURL=URL(fileURLWithPath:"/usr/bin/python3")
                process.arguments=["-I","-B","-u",Bundle.main.url(forResource:"playtest",withExtension:"py")!.path,dir,remote ? "remote":"local"]
                process.standardInput=FileHandle.nullDevice;process.standardError=FileHandle.nullDevice
                process.standardOutput=output
                guard (try? process.run()) != nil else{return "Could not start the test helper."}
                let msg=String(decoding:output.fileHandleForReading.availableData,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
                return msg.isEmpty ? "Game preview unavailable. Check the project and try again.":String(msg.prefix(200))
            }.value
            testing=false
            if generation==rev {testNote=status}
        }
    }
}
