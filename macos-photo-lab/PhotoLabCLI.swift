import Foundation

@main struct PhotoLabCLI {
    static func main() {
        do {try run()}catch{fputs("Storage Saver Studio: "+error.localizedDescription+"\n",stderr);exit(1)}
    }
    static func run()throws {
        let args=Array(CommandLine.arguments.dropFirst())
        if args.isEmpty || args.contains("--help") {
            print("Usage: storage-saver-studio-cli [--preset SETTINGS_JSON_OR_STUDIO_IMAGE] --source PHOTO [PHOTO ...] --out NEW_DIRECTORY [--preserve-jpeg | --preserve-jpeg-sdr] [--jobs 1-4] [--threads N]")
            print("Without --preset, read .sss/default.sss.json from each source folder.")
            print("       storage-saver-studio-cli --meter RAW [target_fraction] [highlight_ceiling]")
            return
        }
        func invalid(_ message:String)->NSError {NSError(domain:"PhotoLab.CLI",code:1,userInfo:[NSLocalizedDescriptionKey:message])}
        if args.first=="--meter" {
            guard (2...4).contains(args.count) else{throw invalid("Usage: --meter RAW [target_fraction] [highlight_ceiling]")}
            let url=URL(fileURLWithPath:args[1])
            guard !PhotoSource.isRendered(url) else{throw invalid("Meter requires a RAW")}
            let target=args.count>=3 ? Double(args[2]) : 0.0325
            guard let target=target,target.isFinite,(0.005...0.25).contains(target) else{throw invalid("Target must be 0.005–0.25")}
            let ceiling=args.count==4 ? Double(args[3]) : 1.2
            guard let ceiling=ceiling,ceiling.isFinite,(0.8...1.5).contains(ceiling) else{throw invalid("Highlight ceiling must be 0.8–1.5")}
            let worker=try Worker()
            let result=try worker.request(["op":"auto_exposure","path":url.path,"advanced":["raw_options": [String:Any]()],"target":target,"highlight_ceiling":ceiling])
            print(String(decoding:try JSONSerialization.data(withJSONObject:result,options:[.sortedKeys]),as:UTF8.self))
            return
        }
        var presetPath:String?,outPath:String?,sources:[String]=[]
        var preserveJPEG=false,forceSDR=false
        var requestedJobs:Int?,requestedThreads:Int?
        var i=0
        while i<args.count {
            switch args[i] {
            case "--preset","--out":
                guard i+1<args.count else{throw invalid("Missing value for "+args[i])}
                if args[i]=="--preset"{presetPath=args[i+1]}else{outPath=args[i+1]};i+=2
            case "--preserve-jpeg":preserveJPEG=true;i+=1
            case "--preserve-jpeg-sdr":preserveJPEG=true;forceSDR=true;i+=1
            case "--jobs","--threads":
                guard i+1<args.count,let value=Int(args[i+1]),value>0 else{throw invalid("Invalid positive integer for "+args[i])}
                if args[i]=="--jobs"{requestedJobs=value}else{requestedThreads=value};i+=2
            case "--source":
                i+=1
                while i<args.count,!args[i].hasPrefix("--"){sources.append(args[i]);i+=1}
            default:throw invalid("Unknown option "+args[i])
            }
        }
        guard let outPath=outPath,!sources.isEmpty else{throw invalid("Specify --source and --out; --preset overrides folder defaults")}
        let fm=FileManager.default,output=URL(fileURLWithPath:outPath)
        guard !fm.fileExists(atPath:output.path) else{throw invalid("Output directory already exists")}
        let sourceURLs=sources.map{URL(fileURLWithPath:$0).resolvingSymlinksInPath()}
        let stems=sourceURLs.map{$0.deletingPathExtension().lastPathComponent.lowercased()}
        guard Set(stems).count==stems.count,sourceURLs.allSatisfy({fm.fileExists(atPath:$0.path)}) else{throw invalid("Missing source or duplicate source stem")}
        func readRecipe(_ url:URL,source:URL)throws->(preset:[String:Any],editor:Any) {
            let data=try EmbeddedRecipe.settingsData(url)
            guard let doc=try JSONSerialization.jsonObject(with:data) as? [String:Any] else{throw invalid("Invalid preset")}
            try RecipeVersions.validate(doc)
            if let preset=doc["pipeline_preset"] as? [String:Any] {return (preset,doc["editor_settings"] ?? NSNull())}
            if doc["tone_in"] != nil {return (doc,NSNull())}
            let snapshot=try FolderPhotoDefaults.decode(data)
            let editor=try JSONSerialization.jsonObject(with:JSONEncoder().encode(snapshot))
            let preset=NativePipeline.preset(settings:snapshot.controls.dictionary,advanced:snapshot.advanced.dictionary,
                baseline:try NativePipeline.loadBaseline(),renderedSource:PhotoSource.isRendered(source))
            return (preset,editor)
        }
        var recipes:[URL:(preset:[String:Any],editor:Any)]=[:]
        for source in sourceURLs {
            let url=presetPath.map{URL(fileURLWithPath:$0)} ?? FolderPhotoDefaults.url(for:source)
            guard fm.fileExists(atPath:url.path) else{throw invalid("No preset at "+url.path)}
            recipes[source]=try readRecipe(url,source:source)
        }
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
                let recipe=recipes[source]!
                let preset=recipe.preset
                let preserving=preserveJPEG && ["jpg","jpeg"].contains(source.pathExtension.lowercased())
                let effective=preserving ? NativePipeline.preserveJPEG(preset,source:source,forceSDR:forceSDR):preset
                if preserving && !forceSDR && AuxiliaryImage.hasHDR(source) && AuxiliaryImage.calibratedHDR(source)==nil {return try worker.preserveOriginal(source,preset:effective,folder:folder)}
                return try worker.export(source,preset:effective,folder:folder,editor:preserving ? NSNull():recipe.editor)
            }
        }
        for result in results {
            let r=try result.get()
            print(String(decoding:try JSONSerialization.data(withJSONObject:r,options:[.sortedKeys]),as:UTF8.self))
        }
    }
}
