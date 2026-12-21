import Foundation
import Darwin

// Use one reader at a time on each machine, with a separate process for movies.
// The helper does not open a server port and exits when its input closes.
final class ReaderChannel: @unchecked Sendable {
    let remote:Bool
    private let lock=NSLock()
    private var process:Process?
    private var writeEnd:FileHandle?
    private var readEnd:FileHandle?
    private var retryAt=Date.distantPast
    private var delay=1.0
    init(remote:Bool){self.remote=remote}
    private func stop(){
        try? writeEnd?.close()
        try? readEnd?.close()
        if let p=process,p.isRunning {p.terminate()}
        process=nil;writeEnd=nil;readEnd=nil
    }
    private func start()throws{
        stop()
        let p=Process(),input=Pipe(),output=Pipe()
        let reader=Bundle.main.url(forResource:"bridge",withExtension:"py")!
        if remote {
            let host = ObserverFiles.remoteHost
            guard !host.isEmpty else { throw URLError(.cannotFindHost) }
            p.executableURL=URL(fileURLWithPath:"/usr/bin/ssh")
            let command="exec /usr/bin/python3 -I -B -u -c 'import sys,base64;exec(compile(base64.b64decode(sys.stdin.buffer.readline()),\"hermes-view-reader\",\"exec\"))' --stdio"
            p.arguments=["-T","-oBatchMode=yes","-oStrictHostKeyChecking=yes","-oConnectTimeout=4","-oServerAliveInterval=5","-oServerAliveCountMax=2","-oClearAllForwardings=yes","-oForwardAgent=no",host,command]
        }else{
            p.executableURL=URL(fileURLWithPath:"/usr/bin/python3")
            p.arguments=["-I","-B","-u",reader.path,"--stdio"]
        }
        p.standardInput=input;p.standardOutput=output;p.standardError=FileHandle.nullDevice
        try p.run()
        process=p;writeEnd=input.fileHandleForWriting;readEnd=output.fileHandleForReading
        if remote {try writeEnd?.write(contentsOf:Data(contentsOf:reader).base64EncodedData()+Data([10]))}
    }
    func read(_ request:Request)throws->Reply {
        lock.lock();defer{lock.unlock()}
        guard retryAt<Date() else{throw URLError(.cannotConnectToHost)}
        do {
            if process?.isRunning != true {try start()}
            guard let reader=readEnd,let writer=writeEnd else {throw URLError(.cannotOpenFile)}
            try writer.write(contentsOf:JSONEncoder().encode(request)+Data([10]))
            var response=Data()
            while response.last != 10 {
                var fd=pollfd(fd:reader.fileDescriptor,events:Int16(POLLIN),revents:0)
                guard Darwin.poll(&fd,1,16000)>0 else {throw URLError(.timedOut)}
                let packet=reader.availableData
                guard !packet.isEmpty && response.count<40000000 else{throw URLError(.badServerResponse)}
                response.append(packet)
            }
            let decoded=try JSONDecoder().decode(Reply.self,from:response)
            delay=1;retryAt = .distantPast
            return decoded
        } catch {
            stop()
            retryAt=Date().addingTimeInterval(delay)
            delay=min(delay*2,15)
            throw error
        }
    }
}
