import Foundation

@main struct FilmstripBenchmark {
    static func main() {
        let count=500
        let sources=(0..<count).map{URL(fileURLWithPath:"/tmp/sss-benchmark-source-\($0).CR3")}
        var timings:[String:[Double]]=[:]
        func measure<T>(_ label:String,_ work:()->T)->T {
            let start=ProcessInfo.processInfo.systemUptime
            let result=work()
            timings[label,default:[]].append((ProcessInfo.processInfo.systemUptime-start)*1000)
            return result
        }
        for _ in 0..<5 {
            var strip=FilmstripSession<Int>()
            let added=measure("append_500"){strip.append(sources,initialState:0)}
            precondition(added.added.count==count)
            let viewports=(0..<400).map { index in
                let start=index*17 % (count-12)
                return Array(added.ids[start..<start+12])
            }
            let visible=measure("400_viewports") {
                viewports.reduce(0) {total,ids in
                    total+ids.compactMap{strip.entry(id:$0)}.count
                }
            }
            precondition(visible==400*12)
            let targets=Set(added.ids.enumerated().filter{$0.offset%5==0}.map(\.element))
            let removal=strip.captureRemoval(targets,activeState:0,activeHistory:EditHistory<Int>())!
            _=strip.remove(targets)
            let restored=measure("restore_100") {strip.restoreRemoval(removal,available:targets)}
            precondition(restored.restored==targets && strip.entries.map(\.id)==added.ids)
        }
        for key in timings.keys.sorted() {
            let values=timings[key]!.sorted()
            print(String(format:"%@ median %.2f ms  min %.2f  max %.2f",key,values[values.count/2],values.first!,values.last!))
        }
    }
}
