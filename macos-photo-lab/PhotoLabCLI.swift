import Foundation

@main struct PhotoLabCLI {
    static func main() {
        do {try run()}catch{fputs("Storage Saver Studio: "+error.localizedDescription+"\n",stderr);exit(1)}
    }
    static func run()throws {
        let args=Array(CommandLine.arguments.dropFirst())
        if args.isEmpty || args.contains("--help") {
            print("Usage: storage-saver-studio-cli --preset SIDE_CAR_OR_PIPELINE_JSON --source PHOTO [PHOTO ...] --out NEW_DIRECTORY [--preserve-jpeg] [--jobs 1-4] [--threads N]")
            return
        }
        func invalid(_ message:String)->NSError {NSError(domain:"PhotoLab.CLI",code:1,userInfo:[NSLocalizedDescriptionKey:message])}
        var presetPath:String?,outPath:String?,sources:[String]=[]
        var preserveJPEG=false
        var requestedJobs:Int?,requestedThreads:Int?
        var i=0
        while i<args.count {
            switch args[i] {
            case "--preset","--out":
                guard i+1<args.count else{throw invalid("Missing value for "+args[i])}
                if args[i]=="--preset"{presetPath=args[i+1]}else{outPath=args[i+1]};i+=2
            case "--preserve-jpeg":preserveJPEG=true;i+=1
            case "--jobs","--threads":
                guard i+1<args.count,let value=Int(args[i+1]),value>0 else{throw invalid("Invalid positive integer for "+args[i])}
                if args[i]=="--jobs"{requestedJobs=value}else{requestedThreads=value};i+=2
            case "--source":
                i+=1
                while i<args.count,!args[i].hasPrefix("--"){sources.append(args[i]);i+=1}
            default:throw invalid("Unknown option "+args[i])
            }
        }
        guard let presetPath=presetPath,let outPath=outPath,!sources.isEmpty else{throw invalid("Specify --preset, --source and --out")}
        let fm=FileManager.default,output=URL(fileURLWithPath:outPath)
        guard !fm.fileExists(atPath:output.path) else{throw invalid("Output directory already exists")}
        let sourceURLs=sources.map{URL(fileURLWithPath:$0).resolvingSymlinksInPath()}
        let stems=sourceURLs.map{$0.deletingPathExtension().lastPathComponent.lowercased()}
        guard Set(stems).count==stems.count,sourceURLs.allSatisfy({fm.fileExists(atPath:$0.path)}) else{throw invalid("Missing source or duplicate source stem")}
        guard let doc=try JSONSerialization.jsonObject(with:Data(contentsOf:URL(fileURLWithPath:presetPath))) as? [String:Any] else{throw invalid("Invalid preset")}
        let preset=doc["pipeline_preset"] as? [String:Any] ?? doc
        let cores=ProcessInfo.processInfo.activeProcessorCount
        if let jobs=requestedJobs,!(1...4).contains(jobs){throw invalid("--jobs must be 1–4")}
        let workers=min(sourceURLs.count,requestedJobs ?? PerformanceBudget.exportWorkers(jobs:sourceURLs.count))
        let budget=requestedThreads ?? PerformanceBudget.exportCPUThreads(workers:workers)
        guard budget>0,budget<=cores,workers*budget<=cores else{throw invalid("Requested jobs × threads exceeds available logical CPUs")}
        try fm.createDirectory(at:output,withIntermediateDirectories:true)
        let results=BoundedBatch.run(sourceURLs,workers:workers){source -> Result<[String:Any],Error> in
            Result {
                let folder=output.appendingPathComponent(source.deletingPathExtension().lastPathComponent)
                try fm.createDirectory(at:folder,withIntermediateDirectories:false)
                let worker=try Worker(quality:.utility,cpuBudget:budget)
                let effective=preserveJPEG && NativePipeline.isJPEGSource(source) ? NativePipeline.preserveJPEG(preset,source:source):preset
                if preserveJPEG && NativePipeline.isJPEGSource(source) && AuxiliaryImage.hasHDR(source) && AuxiliaryImage.calibratedHDR(source)==nil {return try worker.preserveOriginal(source,preset:effective,folder:folder)}
                return try worker.export(source,preset:effective,folder:folder,editor:preserveJPEG && NativePipeline.isJPEGSource(source) ? NSNull():doc["editor_settings"] ?? NSNull())
            }
        }
        for result in results {
            let r=try result.get()
            print(String(decoding:try JSONSerialization.data(withJSONObject:r,options:[.sortedKeys]),as:UTF8.self))
        }
    }
}
