import Foundation
import ImageIO

@main struct FilmstripTests {
    static func chronology() throws {
        let reader=PhotoCaptureTime()
        let date=reader.parse("2020:01:01 04:00:00",fraction:"231",offset:"+04:00")!
        precondition(abs(date.timeIntervalSince1970-1577836800.231)<0.00001)
        precondition(reader.parse("0000:00:00 00:00:00")==nil)
        let folder=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        defer {try? FileManager.default.removeItem(at:folder)}
        let late=folder.appendingPathComponent("a.jpg")
        let early=folder.appendingPathComponent("z.jpg")
        let middle=folder.appendingPathComponent("b.jpg")
        let image=CGContext(data:nil,width:8,height:8,bitsPerComponent:8,bytesPerRow:0,
            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
        for (url,sub) in [(late,"980"),(early,"120"),(middle,"")] {
            let writer=CGImageDestinationCreateWithURL(url as CFURL,"public.jpeg" as CFString,1,nil)!
            let tags = sub.isEmpty ? [:] : ["DateTimeOriginal":"2020:01:01 00:00:00","SubsecTimeOriginal":sub,"OffsetTimeOriginal":"+00:00"]
            CGImageDestinationAddImage(writer,image,[kCGImagePropertyExifDictionary:tags] as CFDictionary)
            precondition(CGImageDestinationFinalize(writer))
        }
        let dates=reader.dates(for:[late,early,middle],deviceDates:[middle:date])
        precondition(dates[early]! < date && dates[late]! > date && dates[middle]==date)
        let modified=Date(timeIntervalSince1970:1600000000)
        try FileManager.default.setAttributes([.modificationDate:modified],ofItemAtPath:middle.path)
        precondition(reader.read(middle)==modified)
        var library=FilmstripSession<Int>()
        let ids=library.append([late,early,middle],initialState:0,dates:dates).ids
        precondition(library.chronologicalIDs==[ids[1],ids[2],ids[0]])
        precondition(library.orderedSelection([late,early])==[ids[1],ids[0]])
        library.selectOnly(ids[2])
        let copy=library.duplicateSelected(activeState:1)[0].copy
        let pending=UUID()
        let camera=library.cameraOrder([(UUID(),late,nil,"a.jpg"),(pending,nil,date.addingTimeInterval(0.1),"card.jpg"),
                                        (UUID(),middle,date,"b.jpg"),(UUID(),early,nil,"z.jpg")])
        precondition(camera==[ids[1],ids[2],copy.id,pending,ids[0]])
        library.selectRange(to:ids[0],in:library.chronologicalIDs,extending:true)
        precondition(library.selectedIDs==[ids[2],copy.id,ids[0]])
        var restored=FilmstripSession<Int>()
        restored.restoreEntries(library.entries)
        precondition(restored.chronologicalIDs==library.chronologicalIDs)
        let before=library.entries.map(\.id)
        library.applyCaptureDates([late:date.addingTimeInterval(-30)])
        precondition(library.chronologicalIDs.first==ids[0] && library.entries.map(\.id)==before)
        print("EXIF order, fractional seconds, timezone, device dates, file fallback, virtual copies and chronological ranges verified")
    }
    static func main() throws {
        try chronology()
        var session=FilmstripSession<Int>()
        let a=URL(fileURLWithPath:"/tmp/a.CR3"),b=URL(fileURLWithPath:"/tmp/b.CR3")
        let result=session.append([a,b,a],initialState:0)
        precondition(result.ids.count==2 && result.added.count==2 && session.entries.count==2)
        let first=result.ids[0],second=result.ids[1]
        var history=EditHistory<Int>()
        precondition(session.select(first,storing:0,history:history)?.state==0)
        history.record(0,after:5,at:1)
        precondition(session.select(second,storing:5,history:history)?.state==5)
        let returned=session.select(first,storing:9,history:EditHistory<Int>())
        precondition(returned?.state==5 && returned?.history.canUndo==true)
        precondition(session.select(second,storing:6,history:history)?.state==9)
        precondition(session.append([a],initialState:99).added.isEmpty)
        let c=URL(fileURLWithPath:"/tmp/c.CR3")
        let third=session.append([c],initialState:0).ids[0]
        precondition(session.neighbor(from:nil,direction:1)==first)
        precondition(session.neighbor(from:first,direction:-1)==nil)
        precondition(session.neighbor(from:first,direction:1)==second)
        precondition(session.neighbor(from:second,direction:-1)==first)
        precondition(session.neighbor(from:second,direction:1)==third)
        precondition(session.neighbor(from:third,direction:1)==nil)
        session.selectOnly(second)
        precondition(session.exportItems(activeState:12).map(\.state)==[12])
        for key in ["p","P","z","Z"] {precondition(PhotoDisposition.shortcut(key) == .picked)}
        precondition(PhotoDisposition.shortcut("x") == .rejected && PhotoDisposition.shortcut("U") == .unmarked)
        precondition(PhotoDisposition.shortcut("q")==nil && PhotoDisposition.shortcut(nil)==nil)
        precondition(session.setDisposition(PhotoDisposition.shortcut("p")!))
        precondition(!session.setDisposition(PhotoDisposition.shortcut("z")!))
        precondition(!session.setDisposition(.picked))
        precondition(session.entries.map(\.disposition)==[.unmarked,.picked,.unmarked])
        precondition(session.setDisposition(.rejected))
        precondition(!session.setDisposition(.rejected))
        precondition(session.entries.map(\.disposition)==[.unmarked,.rejected,.unmarked])
        precondition(session.setDisposition(.unmarked))
        precondition(!session.setDisposition(.unmarked))
        precondition(session.entries.allSatisfy{$0.disposition == .unmarked})
        let all=session.exportItems(activeState:12,scope:.all)
        precondition(all.map{ $0.entry.id }==[first,second,third])
        precondition(all.map(\.state)==[6,12,12])
        precondition(session.selectedIDs==[second] && session.selectedID==second, "Save All must preserve selection")
        session.selectAll()
        precondition(session.setDisposition(.picked))
        precondition(session.entries.allSatisfy{$0.disposition == .picked})
        precondition(session.selectedID==second && session.selectedIDs.count==3)
        let batch=session.exportItems(activeState:12)
        precondition(batch.map{ $0.entry.id }==[first,second,third])
        precondition(batch.map(\.state)==[6,12,12])
        precondition(session.select(third,storing:14,history:history)?.state==14)
        session.selectOnly(third)
        precondition(session.selectedIDs==[third])
        session.selectRange(to:first)
        precondition(session.selectedIDs==Set([first,second,third]))
        let synchronized=session.updateSelectedOthers(inheriting:14,at:2,tracking:false){$0+1}
        precondition(synchronized.map(\.id)==[first,second])
        precondition(session.exportItems(activeState:15).map(\.state)==[7,15,15])
        var picks=session
        picks.selectOnly(second)
        precondition(picks.setDisposition(.rejected))
        picks.selectOnly(third)
        precondition(picks.setDisposition(.unmarked))
        let picked=picks.exportItems(activeState:15,scope:.picked)
        precondition(picked.map{ $0.entry.id }==[first] && picked.map(\.state)==[7])
        let accepted=picks.exportItems(activeState:15,scope:.excludingRejected)
        precondition(accepted.map{ $0.entry.id }==[first,third] && accepted.map(\.state)==[7,15])
        precondition(picks.batchExportScopes()==[.all,.excludingRejected,.picked])
        precondition(picks.batchExportScopes(in:[second,UUID()])==[.all])
        precondition(picks.batchExportScopes(in:[third])==[.all,.excludingRejected])
        precondition(picks.batchExportScopes(in:[UUID()]).isEmpty)
        precondition(picks.selectedIDs==[third] && picks.selectedID==third)
        var mixed=picks
        mixed.selectAll()
        precondition(mixed.setDisposition(.unmarked) && !mixed.setDisposition(.unmarked))
        precondition(mixed.entries.allSatisfy{$0.disposition == .unmarked})
        precondition(mixed.setDisposition(.picked) && !mixed.setDisposition(.picked))
        precondition(mixed.entries.allSatisfy{$0.disposition == .picked})
        precondition(mixed.selectedID==third && mixed.selectedIDs==Set([first,second,third]))
        print("P and Z pick, X rejects, U unmarks and repeated keys preserve review marks and selection")
        var rejected=picks
        rejected.selectAll()
        precondition(rejected.setDisposition(.rejected))
        precondition(rejected.exportItems(activeState:15,scope:.excludingRejected).isEmpty)
        precondition(rejected.exportItems(activeState:15,scope:.all).count==3)
        print("Save all except rejected includes picked and unmarked photos without changing selection")
        picks.selectOnly(first)
        precondition(picks.setDisposition(.unmarked))
        precondition(picks.exportItems(activeState:15,scope:.picked).isEmpty)
        var phase=ThumbnailRenderState()
        precondition(phase.visiblePhase == .original)
        let old=phase.queue()
        precondition(phase.visiblePhase == .pending)
        phase.begin(old);precondition(phase.visiblePhase == .rendering)
        let newest=phase.queue()
        precondition(!phase.complete(old) && phase.visiblePhase == .pending)
        phase.begin(newest);precondition(phase.complete(newest))
        precondition(phase.visiblePhase == .complete && phase.everRendered)
        phase.exportActivity = .pending;precondition(phase.visiblePhase == .pending)
        phase.exportActivity = .rendering;precondition(phase.visiblePhase == .rendering)
        phase.exported();precondition(phase.visiblePhase == .complete)
        let restoredEntries=session.entries
        var reopened=FilmstripSession<Int>()
        reopened.restoreEntries(restoredEntries+[restoredEntries[0]])
        precondition(reopened.entries.count==3 && reopened.selectedID==nil)
        precondition(reopened.entries.allSatisfy{$0.disposition == .picked})
        reopened.selectOnly(first)
        precondition(reopened.select(first,storing:99,history:EditHistory<Int>())?.state==7)
        reopened.selectAll()
        precondition(reopened.remove([second])==nil)
        precondition(reopened.selectedID==first && reopened.selectedIDs==[first,third])
        precondition(reopened.remove([first])==third)
        precondition(reopened.selectedID==nil && reopened.selectedIDs==[third])
        precondition(reopened.select(third,storing:99,history:EditHistory<Int>())?.state==14)
        precondition(reopened.remove([third])==nil && reopened.entries.isEmpty && reopened.selectedID==nil && reopened.selectedIDs.isEmpty)
        precondition(FilmstripSizing.clamped(20)==50)
        precondition(FilmstripSizing.clamped(300)==256)
        precondition(FilmstripSizing.resized(from:128,verticalDrag:-40)==168)
        precondition(FilmstripSizing.resized(from:128,verticalDrag:100)==50)
        // User removal snapshots include the live active edit/history and
        // restore the original order without rolling back unrelated additions.
        var undoSession=FilmstripSession<Int>()
        let originalIDs=undoSession.append([a,b,c],initialState:0).ids
        let aa=originalIDs[0],bb=originalIDs[1],cc=originalIDs[2]
        undoSession.selectOnly(bb)
        _=undoSession.select(bb,storing:0,history:EditHistory<Int>())
        undoSession.selectRange(to:cc)
        _=undoSession.setDisposition(.picked)
        var liveHistory=EditHistory<Int>();liveHistory.record(0,after:42,at:4)
        let removed=undoSession.captureRemoval([bb,cc],activeState:42,activeHistory:liveHistory)!
        precondition(removed.active==bb && removed.selection==[bb,cc])
        precondition(removed.entries.first(where:{$0.id==bb})?.state==42)
        precondition(undoSession.remove(removed.ids)==aa)
        let extra=undoSession.append([URL(fileURLWithPath:"/tmp/later.CR3")],initialState:88).ids[0]
        _=undoSession.select(aa,storing:7,history:EditHistory<Int>())
        let restored=undoSession.restoreRemoval(removed,available:[bb,cc])
        precondition(restored.restored==[bb,cc] && restored.preferred==bb)
        precondition(undoSession.entries.map(\.id)==[aa,bb,cc,extra])
        precondition(undoSession.selectedIDs==[bb,cc] && undoSession.selectedID==aa)
        let restoredActive=undoSession.select(bb,storing:99,history:EditHistory<Int>())!
        precondition(restoredActive.state==42 && restoredActive.disposition == .picked)
        var restoredHistory=restoredActive.history
        precondition(restoredHistory.undo(current:42)==0)
        precondition(undoSession.entries.first(where:{$0.id==aa})?.state==99)
        // Re-doing the removal must not touch other entries.
        _=undoSession.remove(removed.ids)
        precondition(undoSession.entries.map(\.id)==[aa,extra])
        // Missing or re-dropped sources must not be resurrected as duplicates.
        let readded=undoSession.append([b],initialState:5).ids[0]
        let skipped=undoSession.restoreRemoval(removed,available:[bb])
        precondition(skipped.restored.isEmpty && undoSession.entries.contains(where:{$0.id==readded}))
        // Restoring separated runs respects surviving neighbors and does
        // not displace copies inserted next to them in the meantime.
        var interleaved=FilmstripSession<Int>()
        let five=(0..<5).map{URL(fileURLWithPath:"/tmp/interleaved-\($0).CR3")}
        let interleavedIDs=interleaved.append(five,initialState:1).ids
        let missing:Set<UUID>=[interleavedIDs[0],interleavedIDs[2],interleavedIDs[4]]
        let runs=interleaved.captureRemoval(missing,activeState:1,activeHistory:EditHistory<Int>())!
        _=interleaved.remove(missing)
        precondition(missing.allSatisfy{interleaved.entry(id:$0)==nil})
        interleaved.selectAll()
        let inserted=interleaved.duplicateSelected(activeState:1).map{ $0.copy.id }
        precondition(interleaved.restoreRemoval(runs,available:missing).restored==missing)
        precondition(interleaved.entries.map(\.id)==[interleavedIDs[0],interleavedIDs[1],inserted[0],interleavedIDs[2],interleavedIDs[3],interleavedIDs[4],inserted[1]])
        precondition(interleaved.entry(id:interleavedIDs[2])?.source==five[2].standardizedFileURL)
        precondition(interleaved.neighbor(from:interleavedIDs[2],direction:-1)==inserted[0])
        let repeated=interleaved.append([five[0],five[2],five[0]],initialState:99)
        precondition(repeated.ids==[interleavedIDs[0],interleavedIDs[2]] && repeated.added.isEmpty)
        // Virtual copies share the source file but never its edit state,
        // history, review mark or persisted identity.
        var variants=FilmstripSession<Int>()
        let base=variants.append([a,b],initialState:0).ids[0]
        variants.selectOnly(base)
        _=variants.select(base,storing:0,history:EditHistory<Int>())
        _=variants.setDisposition(.picked)
        let instant=Date(timeIntervalSince1970:1_765_000_000.123)
        let reference=PhotoReference(source:URL(fileURLWithPath:"/tmp/reference.jpg"),visible:false)
        precondition(variants.setReference(reference,for:base))
        let copy1=variants.duplicateSelected(activeState:42,at:instant)[0].copy
        precondition(copy1.reference==reference)
        // An automatic output association cannot enable the pane, even
        // if an old caller passes a visible link.
        precondition(!variants.setReference(PhotoReference(source:reference.source,visible:true),for:copy1.id))
        precondition(variants.entries.first(where:{$0.id==copy1.id})?.showsReference==false)
        precondition(variants.setReferenceVisibility(true,for:copy1.id))
        precondition(variants.entries.first(where:{$0.id==copy1.id})?.reference?.visible==true)
        precondition(variants.entries.first(where:{$0.id==base})?.reference==reference)
        let replacement=PhotoReference(source:URL(fileURLWithPath:"/tmp/batch-output.jpg"),visible:true)
        precondition(variants.setReference(replacement,for:base))
        precondition(variants.entries.first(where:{$0.id==base})?.reference?.visible==false)
        precondition(variants.setReference(replacement,for:copy1.id))
        precondition(variants.entries.first(where:{$0.id==copy1.id})?.reference?.visible==true)
        var legacyEntry=variants.entries.first(where:{$0.id==base})!
        legacyEntry.reference=PhotoReference(source:reference.source,visible:true)
        legacyEntry.referencePaneEnabled=nil
        let manualEntry=variants.entries.first(where:{$0.id==copy1.id})!
        var restoredReferences=FilmstripSession<Int>()
        restoredReferences.restoreEntries([legacyEntry,manualEntry])
        precondition(restoredReferences.entries[0].reference?.source==reference.source && !restoredReferences.entries[0].showsReference)
        precondition(restoredReferences.entries[0].reference?.visible==false && restoredReferences.entries[1].showsReference)

        precondition(copy1.source==a && copy1.id != base && copy1.opened && copy1.state==42)
        precondition(copy1.disposition == .unmarked && !copy1.history.canUndo)
        precondition(variants.entries[1].id==copy1.id)
        variants.selectOnly(copy1.id)
        _=variants.select(copy1.id,storing:42,history:EditHistory<Int>())
        let copy2=variants.duplicateSelected(activeState:81,at:instant)[0].copy
        precondition(copy2.showsReference && copy2.reference?.source==replacement.source)
        precondition(copy2.virtualCopy != copy1.virtualCopy && copy2.displayName != copy1.displayName)
        variants.selectOnly(copy2.id)
        _=variants.select(copy2.id,storing:81,history:EditHistory<Int>())
        precondition(variants.exportItems(activeState:99,scope:.all).map(\.state)==[42,81,99,99])
        precondition(variants.append([a],initialState:0).ids==[base])
        let restoredVariants=variants.entries
        var restoredCopies=FilmstripSession<Int>()
        restoredCopies.restoreEntries(restoredVariants+[copy1,copy2])
        precondition(restoredCopies.entries.count==4)
        precondition(restoredCopies.appendVariants([(a,copy1.virtualCopy)],initialState:0).ids==[copy1.id])
        let copyRemoval=variants.captureRemoval([copy1.id],activeState:99,activeHistory:EditHistory<Int>())!
        _=variants.remove(copyRemoval.ids)
        precondition(variants.restoreRemoval(copyRemoval,available:[copy1.id]).restored==[copy1.id])
        precondition(variants.entries.map(\.id)==restoredVariants.map(\.id))
        variants.selectAll()
        let batchCopies=variants.duplicateSelected(activeState:100,at:instant)
        precondition(batchCopies.count==4 && Set(batchCopies.compactMap{ $0.copy.virtualCopy?.id }).count==4)
        var multi=FilmstripSession<Int>()
        let multiIDs=multi.append([a,b,c],initialState:0).ids
        multi.selectOnly(multiIDs[0])
        precondition(multi.toggleSelection(multiIDs[2],active:multiIDs[0])==multiIDs[2])
        precondition(multi.selectedIDs==[multiIDs[0],multiIDs[2]])
        var keyboard=multi
        keyboard.selectRange(to:multiIDs[1],extending:true)
        precondition(keyboard.selectedIDs==Set(multiIDs))
        keyboard.selectRange(to:multiIDs[2],extending:true)
        precondition(keyboard.selectedIDs==[multiIDs[0],multiIDs[2]])
        keyboard.selectOnly(multiIDs[0])
        keyboard.selectRange(to:multiIDs[2],in:[multiIDs[0],multiIDs[2]],extending:true)
        precondition(keyboard.selectedIDs==[multiIDs[0],multiIDs[2]])
        keyboard.selectRange(to:multiIDs[0],extending:true)
        precondition(keyboard.selectedIDs==[multiIDs[0]])
        precondition(multi.toggleSelection(multiIDs[0],active:multiIDs[2])==multiIDs[2])
        precondition(multi.selectedIDs==[multiIDs[2]])
        precondition(multi.toggleSelection(multiIDs[2],active:multiIDs[2])==multiIDs[2])
        multi.selectRange(to:multiIDs[0])
        precondition(multi.selectedIDs==Set(multiIDs))
        precondition(multi.toggleSelection(multiIDs[2],active:multiIDs[2])==multiIDs[0])
        precondition(multi.selectedIDs==[multiIDs[0],multiIDs[1]])
        multi.selectOnly(multiIDs[2])
        precondition(multi.selectedIDs==[multiIDs[2]])
        // Reproduce a deferred carousel click: old source is still active
        // while only the new destination is highlighted in selectedIDs.
        var pending=FilmstripSession<Int>()
        let ids=pending.append([a,b],initialState:0).ids
        pending.selectOnly(ids[0]);_=pending.select(ids[0],storing:11,history:EditHistory<Int>())
        pending.selectOnly(ids[1]);_=pending.select(ids[1],storing:11,history:EditHistory<Int>())
        pending.selectOnly(ids[0]);_=pending.select(ids[0],storing:22,history:EditHistory<Int>())
        pending.selectOnly(ids[1])
        precondition(pending.selectedID==ids[0] && pending.selectedIDs==[ids[1]])
        precondition(pending.clipboardSource(activeState:33,preferredID:ids[1])?.state==22)
        let pasted=pending.updateSelectedOthers(inheriting:33,at:100,tracking:false){$0+100}
        precondition(pasted.count==1 && pasted[0].id==ids[1] && pasted[0].state==122 && pasted[0].history.canUndo)
        precondition(pending.clipboardSource(activeState:33,preferredID:ids[1])?.state==122)
        let activated=pending.select(ids[1],storing:33,history:EditHistory<Int>())
        precondition(activated?.state==122 && pending.entries.first?.state==33,"Paste must reach highlighted destination, not old active source")
        print("Deferred carousel selection copy/paste routing and independent undo verified")
        print("Virtual-copy creation, independent edits, re-drop, removal restoration and multi-photo duplication verified")
        print("Filmstrip resize, range selection, synchronized edits, render phases, missing-source removal and individual state verified")
    }
}
