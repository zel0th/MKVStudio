import Foundation
import Darwin

@main struct ProcessOutputBenchmark {
    struct CPU {
        let wrapper: Double
        let children: Double
        static func read() -> CPU {
            var own = rusage(), children = rusage()
            getrusage(RUSAGE_SELF, &own)
            getrusage(RUSAGE_CHILDREN, &children)
            func seconds(_ value: rusage) -> Double {
                Double(value.ru_utime.tv_sec + value.ru_stime.tv_sec)
                    + Double(value.ru_utime.tv_usec + value.ru_stime.tv_usec) / 1e6
            }
            return CPU(wrapper: seconds(own), children: seconds(children))
        }
    }

    static func main() async throws {
        let args = CommandLine.arguments
        guard args.count == 5, ["metadata", "diagnostics"].contains(args[1]),
              let limit = Int(args[3]), limit >= 1024 else {
            fatalError("usage: benchmark MODE PAYLOAD LIMIT RESULT_DIRECTORY")
        }
        let mode = args[1]
        let payload = URL(fileURLWithPath: args[2])
        let resultDirectory = URL(fileURLWithPath: args[4], isDirectory: true)
        let buffer = mode == "diagnostics" ? ProcessOutputBuffer() : nil
        let begin = CPU.read(), clock = DispatchTime.now().uptimeNanoseconds
        // Exercise the actual ProcessRunner implementation and its private
        // capture/mailbox behavior. cat reads only our local synthetic bytes.
        let result = try await ProcessRunner.run(executable: URL(fileURLWithPath: "/bin/cat"),
              arguments: [payload.path], outputLimit: limit, outputBuffer: buffer)
        let mailbox = buffer?.drain() ?? []
        let endClock = DispatchTime.now().uptimeNanoseconds, end = CPU.read()
        let output = Data(result.output.utf8)
        let lines = try JSONSerialization.data(withJSONObject: mailbox)
        // Result serialization happens outside the timed ProcessRunner phase.
        try output.write(to: resultDirectory.appendingPathComponent("output.bin"))
        try lines.write(to: resultDirectory.appendingPathComponent("mailbox.json"))
        let metrics: [String: Any] = [
            "exit_code": result.exitCode,
            "wall_s": Double(endClock - clock) / 1e9,
            "wrapper_cpu_s": end.wrapper - begin.wrapper,
            "child_cpu_s": end.children - begin.children,
            "output_bytes": output.count,
            "mailbox_entries": mailbox.count
        ]
        let json = try JSONSerialization.data(withJSONObject: metrics, options: [.sortedKeys])
        FileHandle.standardOutput.write(json + Data([10]))
    }
}
