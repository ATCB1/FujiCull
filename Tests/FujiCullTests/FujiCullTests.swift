import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import FujiCullCore

@Suite("FujiCull V2 Core, Metadata, Burst, Misc & Importer Tests")
struct FujiCullTests {
    private func withTempDirectory(_ body: (URL) async throws -> Void) async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("FujiCullTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try await body(dir)
    }

    // MARK: - V1 Foundation Tests

    @Test("Relative path calculation and FINAL mirroring handles flat, nested, misc/, and prefix traps")
    func relativePathMirroringSimpleAndNested() async throws {
        try await withTempDirectory { root in
            let editingRoot = root.appendingPathComponent("EDITING", isDirectory: true)
            let finalRoot = root.appendingPathComponent("FINAL", isDirectory: true)
            let nested = editingRoot
                .appendingPathComponent("Japan_Trip", isDirectory: true)
                .appendingPathComponent("Day_01", isDirectory: true)
            let siblingPrefixTrap = root.appendingPathComponent("EDITING_EXTRA/2026-12-10", isDirectory: true)

            try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: finalRoot, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: siblingPrefixTrap, withIntermediateDirectories: true)

            #expect(PathMirrorService.relativePath(from: editingRoot, to: nested) == "Japan_Trip/Day_01")
            #expect(PathMirrorService.relativePath(from: editingRoot, to: editingRoot) == "")
            #expect(PathMirrorService.relativePath(from: editingRoot, to: siblingPrefixTrap) == nil)

            let mirrored = try PathMirrorService.mirroredFinalDirectory(
                editingRoot: editingRoot,
                finalRoot: finalRoot,
                shootFolder: nested
            )
            let miscDir = try PathMirrorService.mirroredMiscDirectory(
                editingRoot: editingRoot,
                finalRoot: finalRoot,
                shootFolder: nested
            )
            #expect(
                PathMirrorService.canonicalDirectoryURL(mirrored).path
                    == PathMirrorService.canonicalDirectoryURL(finalRoot.appendingPathComponent("Japan_Trip/Day_01")).path
            )
            #expect(
                PathMirrorService.canonicalDirectoryURL(miscDir).path
                    == PathMirrorService.canonicalDirectoryURL(finalRoot.appendingPathComponent("Japan_Trip/Day_01/misc")).path
            )
        }
    }

    @Test("Folder scanner pairs RAW+JPEG case-insensitively and ignores hidden files & JPEG/ subfolder")
    func folderScannerPairsAndIgnoresHiddenAndSubdirectories() async throws {
        try await withTempDirectory { shoot in
            let jpegSub = shoot.appendingPathComponent("JPEG", isDirectory: true)
            try FileManager.default.createDirectory(at: jpegSub, withIntermediateDirectories: true)

            let filesToCreate = [
                "DSCF1605.RAF",
                "dscf1605.jpg",
                "DSCF1606.RAF",
                "DSCF1607.JPEG",
                "DSCF1602.ARW",
                "DSCF1602.JPG",
                ".DS_Store",
                ".hidden.RAF",
                "notes.txt",
                "DSCF1608.MOV",
                "JPEG/DSCF9999.JPG"
            ]

            for relative in filesToCreate {
                let fileURL = shoot.appendingPathComponent(relative)
                try Data("test".utf8).write(to: fileURL)
            }

            let scanner = FolderScanner()
            let pairs = try scanner.scan(shootFolder: shoot)

            #expect(pairs.map(\.baseName) == ["DSCF1602", "DSCF1605", "DSCF1606", "DSCF1607"])
            #expect(pairs[0].pairType == .paired)
            #expect(pairs[1].pairType == .paired)
            #expect(pairs[2].pairType == .rawOnly)
            #expect(pairs[3].pairType == .jpegOnly)
        }
    }

    @Test("JPEG full decode, screen proxy decode, and thumbnail decode respect EXIF portrait orientation")
    func jpegDecoderRespectsEXIFPortraitOrientation() async throws {
        try await withTempDirectory { dir in
            let jpegURL = dir.appendingPathComponent("portrait_test.jpg")

            let width = 120
            let height = 60
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let ctx = try #require(
                CGContext(
                    data: nil,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            )
            ctx.setFillColor(red: 0.2, green: 0.6, blue: 0.8, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

            let rawImage = try #require(ctx.makeImage())
            let destination = try #require(
                CGImageDestinationCreateWithURL(
                    jpegURL as CFURL,
                    UTType.jpeg.identifier as CFString,
                    1,
                    nil
                )
            )

            let props: [CFString: Any] = [kCGImagePropertyOrientation: 6]
            CGImageDestinationAddImage(destination, rawImage, props as CFDictionary)
            #expect(CGImageDestinationFinalize(destination))

            let decoder = RawImageDecoder()
            let decodedFull = try decoder.decodeJPEG(at: jpegURL, tier: .full)
            #expect(decodedFull.image.width == 60)
            #expect(decodedFull.image.height == 120)
            #expect(decodedFull.nativePixelSize == CGSize(width: 60, height: 120))

            let decodedProxy = try decoder.decodeJPEG(at: jpegURL, tier: .proxy(maxPixelSize: 80))
            #expect(decodedProxy.image.height > decodedProxy.image.width)
            #expect(decodedProxy.nativePixelSize == CGSize(width: 60, height: 120))
        }
    }

    // MARK: - V2 Phase 1 Tests: Metadata Parser & Preview Disk Cache

    @Test("Native Fujifilm MakerNote parser extracts EXIF & film simulation recipe from real RAF and JPG samples")
    func realFujifilmSampleMetadataParsing() throws {
        let rafURL = URL(fileURLWithPath: "/Users/avi/Desktop/photography/Editing/10-12-26/DSCF1588.RAF")
        let jpgURL = URL(fileURLWithPath: "/Users/avi/Desktop/photography/Editing/10-12-26/JPEG/DSCF1588.JPG")
        let acrosURL = URL(fileURLWithPath: "/Users/avi/Desktop/photography/Editing/10-12-26/DSCF1641.RAF")
        let gfxURL = URL(fileURLWithPath: "/Users/avi/Desktop/photography/Final/10-12-26/DSCF9908.JPG")

        guard FileManager.default.fileExists(atPath: rafURL.path),
              FileManager.default.fileExists(atPath: jpgURL.path) else {
            return
        }

        let parser = MetadataParser()
        let pair = PhotoPair(id: "dscf1588", baseName: "DSCF1588", rawURL: rafURL, jpegURL: jpgURL)
        let meta = parser.parsePair(pair)

        #expect(meta.cameraMake == "FUJIFILM")
        #expect(meta.cameraModel == "X-S20")
        #expect(meta.lensModel?.contains("27/2.8") == true)
        #expect(meta.filmSimulation == "Nostalgic Neg.")
        #expect(meta.dynamicRange == "DR400")
        #expect(meta.grainEffect == "Weak · Small")
        #expect(meta.highlightTone == "+1")
        #expect(meta.shadowTone == "+1")
        #expect(meta.colorSaturation == "+3 (Very High)")
        #expect(meta.sharpness == "0 (Normal)")
        #expect(meta.highISONoiseReduction == "0 (Normal)")
        #expect(meta.colorChromeEffect == "Strong")
        #expect(meta.colorChromeFXBlue == "Off")
        #expect(meta.clarity == "-2")
        #expect(meta.whiteBalance == "Auto")
        #expect(meta.whiteBalanceShift == "R +3, B -2")
        #expect(meta.pixelWidth == 6240)
        #expect(meta.pixelHeight == 4160)

        if FileManager.default.fileExists(atPath: acrosURL.path) {
            let acrosMeta = parser.parseFile(at: acrosURL)
            #expect(acrosMeta.filmSimulation == "Acros + Ye Filter")
            #expect(acrosMeta.sequenceNumber == 1)
            #expect(acrosMeta.driveMode == 1)
        }

        if FileManager.default.fileExists(atPath: gfxURL.path) {
            let gfxMeta = parser.parseFile(at: gfxURL)
            #expect(gfxMeta.cameraModel == "GFX100RF")
            #expect(gfxMeta.filmSimulation == "REALA ACE")
            #expect(gfxMeta.pixelWidth == 11648)
            #expect(gfxMeta.pixelHeight == 8736)
        }
    }

    @Test("PreviewDiskCache keys on lens-correction toggle and stores/loads/clears proxies cleanly")
    func previewDiskCacheKeyingAndCleanup() async throws {
        try await withTempDirectory { dir in
            let cache = PreviewDiskCache(cacheDirectory: dir.appendingPathComponent("Cache", isDirectory: true))
            let fakeRAF = dir.appendingPathComponent("DSCF0001.RAF")
            try Data("dummy".utf8).write(to: fakeRAF)

            let keyOn = cache.cacheKey(for: fakeRAF, role: .raw, lensCorrectionEnabled: true, maxPixelSize: 2560)
            let keyOff = cache.cacheKey(for: fakeRAF, role: .raw, lensCorrectionEnabled: false, maxPixelSize: 2560)
            #expect(keyOn != keyOff)

            let colorSpace = CGColorSpaceCreateDeviceRGB()
            let ctx = try #require(
                CGContext(
                    data: nil,
                    width: 64,
                    height: 48,
                    bitsPerComponent: 8,
                    bytesPerRow: 64 * 4,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            )
            ctx.setFillColor(red: 0.4, green: 0.4, blue: 0.4, alpha: 1.0)
            ctx.fill(CGRect(x: 0, y: 0, width: 64, height: 48))
            let img = try #require(ctx.makeImage())

            cache.storeProxy(
                img,
                nativePixelSize: CGSize(width: 6240, height: 4160),
                isLensCorrectionSupported: false,
                for: fakeRAF,
                role: .raw,
                lensCorrectionEnabled: true,
                maxPixelSize: 2560
            )

            let loaded = try #require(
                cache.loadProxy(for: fakeRAF, role: .raw, lensCorrectionEnabled: true, maxPixelSize: 2560)
            )
            #expect(loaded.nativePixelSize == CGSize(width: 6240, height: 4160))
            #expect(loaded.isLensCorrectionSupported == false)
            #expect(cache.loadProxy(for: fakeRAF, role: .raw, lensCorrectionEnabled: false, maxPixelSize: 2560) == nil)
            #expect(cache.stats().fileCount == 1)

            cache.clearCache()
            #expect(cache.stats().fileCount == 0)
        }
    }

    // MARK: - V2 Phase 2 Tests: Keep JPEG Misc, Smart Compression, Burst Grouping & Zoom Persistence

    @Test("Single-file items enforce valid compatibility across all 5 flags including Keep JPEG Misc")
    func singleFileFlagCompatibility() {
        let rawURL = URL(fileURLWithPath: "/tmp/DSCF0001.RAF")
        let jpgURL = URL(fileURLWithPath: "/tmp/DSCF0001.JPG")

        let paired = PhotoPair(id: "dscf0001", baseName: "DSCF0001", rawURL: rawURL, jpegURL: jpgURL)
        let rawOnly = PhotoPair(id: "dscf0002", baseName: "DSCF0002", rawURL: rawURL, jpegURL: nil)
        let jpegOnly = PhotoPair(id: "dscf0003", baseName: "DSCF0003", rawURL: nil, jpegURL: jpgURL)

        for flag in CullFlag.allCases {
            #expect(flag.isValid(for: paired))
        }

        #expect(CullFlag.keepRAW.isValid(for: rawOnly))
        #expect(!CullFlag.keepJPEG.isValid(for: rawOnly))
        #expect(!CullFlag.keepJPEGMisc.isValid(for: rawOnly))
        #expect(CullFlag.keepRAWMisc.isValid(for: rawOnly))
        #expect(!CullFlag.keepBoth.isValid(for: rawOnly))
        #expect(CullFlag.discard.isValid(for: rawOnly))

        #expect(!CullFlag.keepRAW.isValid(for: jpegOnly))
        #expect(CullFlag.keepJPEG.isValid(for: jpegOnly))
        #expect(CullFlag.keepJPEGMisc.isValid(for: jpegOnly))
        #expect(!CullFlag.keepRAWMisc.isValid(for: jpegOnly))
        #expect(!CullFlag.keepBoth.isValid(for: jpegOnly))
        #expect(CullFlag.discard.isValid(for: jpegOnly))
    }

    @Test("Keep JPEG Misc moves <=4 MB JPEGs untouched and smart-compresses >4 MB JPEGs preserving Fujifilm metadata")
    func keepJPEGMiscUntouchedAndSmartCompression() async throws {
        try await withTempDirectory { root in
            let editingRoot = root.appendingPathComponent("EDITING", isDirectory: true)
            let finalRoot = root.appendingPathComponent("FINAL", isDirectory: true)
            let shoot = editingRoot.appendingPathComponent("2026-12-10_Test", isDirectory: true)
            try FileManager.default.createDirectory(at: shoot, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: finalRoot, withIntermediateDirectories: true)

            // 1. Small <=4 MB JPEG should move untouched byte-for-byte
            let smallJPG = shoot.appendingPathComponent("DSCF0100.JPG")
            let smallPayload = Data(repeating: 0xAB, count: 128 * 1024)
            try smallPayload.write(to: smallJPG)

            let scanner = FolderScanner()
            let pairs = try scanner.scan(shootFolder: shoot)
            let decisions: [String: CullFlag] = ["dscf0100": .keepJPEGMisc]
            let engine = BatchExecutionEngine()
            let plan = engine.buildPlan(
                shootFolder: shoot,
                editingRoot: editingRoot,
                finalRoot: finalRoot,
                pairs: pairs,
                decisions: decisions
            )

            #expect(plan.jpegsMovingToMiscUntouchedCount == 1)
            #expect(plan.jpegsCompressingToMiscCount == 0)

            let result = await engine.execute(
                plan: plan,
                decisions: decisions,
                conflictStrategy: .requireManualResolution,
                onProgress: { _ in }
            )
            #expect(result.allSucceeded)
            #expect(result.exportedToMiscCount == 1)
            #expect(result.compressedToMiscCount == 0)

            let destSmall = finalRoot.appendingPathComponent("2026-12-10_Test/misc/DSCF0100.JPG")
            #expect(try Data(contentsOf: destSmall) == smallPayload)

            // 1b. Keep RAW Misc plans conversion to FINAL/<rel>/misc/<baseName>.JPG and protects RAW on collision skip
            let rawFile = shoot.appendingPathComponent("DSCF0200.RAF")
            let jpgFile = shoot.appendingPathComponent("DSCF0200.JPG")
            try Data("raw200".utf8).write(to: rawFile)
            try Data("jpg200".utf8).write(to: jpgFile)
            let existingMiscConflict = finalRoot.appendingPathComponent("2026-12-10_Test/misc/DSCF0200.JPG")
            try Data("existing_misc".utf8).write(to: existingMiscConflict)

            let rawMiscPairs = try scanner.scan(shootFolder: shoot)
            let rawMiscDecisions: [String: CullFlag] = ["dscf0200": .keepRAWMisc]
            let rawMiscPlan = engine.buildPlan(
                shootFolder: shoot,
                editingRoot: editingRoot,
                finalRoot: finalRoot,
                pairs: rawMiscPairs,
                decisions: rawMiscDecisions
            )
            #expect(rawMiscPlan.rawsConvertingToMiscCount == 1)
            #expect(rawMiscPlan.conflicts.count == 1)
            #expect(rawMiscPlan.conflicts.first?.destinationURL.lastPathComponent == "DSCF0200.JPG")

            let skipResult = await engine.execute(
                plan: rawMiscPlan,
                decisions: rawMiscDecisions,
                conflictStrategy: .skipConflicting,
                onProgress: { _ in }
            )
            #expect(skipResult.movedToTrashCount == 0)
            #expect(FileManager.default.fileExists(atPath: rawFile.path))
            #expect(FileManager.default.fileExists(atPath: jpgFile.path))

            // 2. Real >15 MB Fujifilm JPEG smart-compressed to <= 4.0 MB while preserving MakerNote metadata
            let realSample = URL(fileURLWithPath: "/Users/avi/Desktop/photography/Editing/10-12-26/JPEG/DSCF1588.JPG")
            if FileManager.default.fileExists(atPath: realSample.path) {
                let outCompressed = root.appendingPathComponent("compressed_misc.JPG")
                let compressor = JPEGCompressionService()
                #expect(compressor.requiresCompression(at: realSample))

                let outcome = try compressor.compressPreservingMetadata(from: realSample, to: outCompressed)
                #expect(outcome.wasCompressed)
                #expect(outcome.outputBytes > 2_500_000)
                #expect(outcome.outputBytes <= JPEGCompressionService.maxUntouchedBytes)

                // Verify Fujifilm MakerNote + EXIF survived compression intact!
                let parsedOut = MetadataParser().parseFile(at: outCompressed)
                #expect(parsedOut.cameraModel == "X-S20")
                #expect(parsedOut.filmSimulation == "Nostalgic Neg.")
                #expect(parsedOut.whiteBalanceShift == "R +3, B -2")
            }
        }
    }

    @Test("BurstDetector groups by Fujifilm sequence numbers first and falls back to timestamp proximity")
    func burstDetectorMakerNoteAndTimestampFallback() {
        let baseDate = Date(timeIntervalSince1970: 1_765_300_000)
        let pairs = (1...6).map { idx in
            PhotoPair(
                id: "dscf000\(idx)",
                baseName: "DSCF000\(idx)",
                rawURL: URL(fileURLWithPath: "/tmp/DSCF000\(idx).RAF"),
                jpegURL: nil
            )
        }

        func makeMeta(offset: TimeInterval, drive: UInt16?, seq: UInt16?) -> PhotoMetadata {
            var m = PhotoMetadata()
            m.captureDate = baseDate.addingTimeInterval(offset)
            m.driveMode = drive
            m.sequenceNumber = seq
            return m
        }

        // Shots 1-3: MakerNote burst (seq 1, 2, 3) even with 2.0s gap between 2 and 3
        // Shot 4: explicit new shutter press (seq 1) 0.5s later -> separate from burst 1-3
        // Shots 4-5: timestamp fallback (0.8s apart, no burst seq increment) -> grouped into burst 4-5
        // Shot 6: 20s later -> standalone
        let meta: [String: PhotoMetadata] = [
            "dscf0001": makeMeta(offset: 0.0, drive: 1, seq: 1),
            "dscf0002": makeMeta(offset: 0.3, drive: 1, seq: 2),
            "dscf0003": makeMeta(offset: 2.3, drive: 1, seq: 3),
            "dscf0004": makeMeta(offset: 2.8, drive: 1, seq: 1),
            "dscf0005": makeMeta(offset: 3.6, drive: 0, seq: 0),
            "dscf0006": makeMeta(offset: 25.0, drive: 0, seq: 0)
        ]

        let groups = BurstDetector().detectBursts(
            pairs: pairs,
            metadataByPairID: meta,
            fallbackThresholdSeconds: 1.5
        )

        #expect(groups.count == 2)
        #expect(groups[0].pairIDs == ["dscf0001", "dscf0002", "dscf0003"])
        #expect(groups[0].detectedByMakerNote == true)
        #expect(groups[1].pairIDs == ["dscf0004", "dscf0005"])
    }

    @MainActor
    @Test("Burst-aware zoom persistence keeps zoom within same burst and resets outside burst")
    func burstAwareZoomPersistenceAndUndo() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FujiCullTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let editingRoot = root.appendingPathComponent("EDITING", isDirectory: true)
        let finalRoot = root.appendingPathComponent("FINAL", isDirectory: true)
        let shoot = editingRoot.appendingPathComponent("2026-12-10", isDirectory: true)
        try FileManager.default.createDirectory(at: shoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: finalRoot, withIntermediateDirectories: true)

        for n in 1...3 {
            try Data("r\(n)".utf8).write(to: shoot.appendingPathComponent("DSCF000\(n).RAF"))
            try Data("j\(n)".utf8).write(to: shoot.appendingPathComponent("DSCF000\(n).JPG"))
        }

        let suiteName = "FujiCullTests.\(UUID().uuidString)"
        let testDefaults = try #require(UserDefaults(suiteName: suiteName))
        defer { testDefaults.removePersistentDomain(forName: suiteName) }

        let vm = CullingViewModel(bookmarkStore: BookmarkStore(defaults: testDefaults))
        vm.setEditingRoot(editingRoot)
        vm.setFinalRoot(finalRoot)
        vm.openShootFolder(shoot)

        // Mark shots 1 & 2 as a burst; shot 3 is standalone
        let id1 = try #require(vm.pairs.first(where: { $0.localPairKey == "dscf0001" })?.id)
        let id2 = try #require(vm.pairs.first(where: { $0.localPairKey == "dscf0002" })?.id)
        let id3 = try #require(vm.pairs.first(where: { $0.localPairKey == "dscf0003" })?.id)

        vm.applyDetectedBursts([
            BurstGroup(id: "burst-dscf0001", pairIDs: [id1, id2], detectedByMakerNote: true)
        ])

        let zoomed = ViewportTransform(isFitToView: false, scale: 1.5, focalPoint: CGPoint(x: 0.35, y: 0.65))
        vm.updateRAWTransform(zoomed)
        #expect(vm.jpegTransform == zoomed)

        // Move within SAME burst (1 -> 2): zoom & focal point MUST be preserved!
        vm.selectPair(id: id2)
        #expect(vm.rawTransform == zoomed)
        #expect(vm.jpegTransform == zoomed)

        // Move OUTSIDE burst (2 -> 3): zoom MUST reset to Fit-to-View!
        vm.selectPair(id: id3)
        #expect(vm.rawTransform.isFitToView)
        #expect(vm.jpegTransform.isFitToView)
    }

    // MARK: - V2 Phase 3 Tests: SD Card Importer, Late-Night Cutoff, Group Editing & Copy-Only Safety

    @Test("SDCardScanner pairs photos recursively and strictly ignores all video files")
    func sdCardScannerIgnoresVideos() async throws {
        try await withTempDirectory { card in
            let dcim = card.appendingPathComponent("DCIM/100_FUJI", isDirectory: true)
            try FileManager.default.createDirectory(at: dcim, withIntermediateDirectories: true)

            let files = [
                "DSCF0001.RAF",
                "DSCF0001.JPG",
                "DSCF0002.RAF",
                "DSCF0003.MOV",
                "DSCF0004.MP4",
                "DSCF0005.M4V",
                "DSCF0006.AVI",
                "DSCF0007.MTS"
            ]
            for name in files {
                try Data("sample".utf8).write(to: dcim.appendingPathComponent(name))
            }

            let items = await SDCardScanner().scanSource(at: card)
            #expect(items.map(\.baseName) == ["DSCF0001", "DSCF0002"])
            #expect(items[0].pairType == .paired)
            #expect(items[1].pairType == .rawOnly)
        }
    }

    @Test("Late-night 4 AM day-cutoff grouping, mid-row split, merge, and safe copy-only import")
    func importGroupingAndCopyOnlyExecution() async throws {
        try await withTempDirectory { root in
            let cardDir = root.appendingPathComponent("SD_CARD/DCIM/100_FUJI", isDirectory: true)
            let editingRoot = root.appendingPathComponent("EDITING", isDirectory: true)
            try FileManager.default.createDirectory(at: cardDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: editingRoot, withIntermediateDirectories: true)

            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone.current

            func makeDate(year: Int, month: Int, day: Int, hour: Int, minute: Int) -> Date {
                cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
            }

            let f1 = cardDir.appendingPathComponent("DSCF0001.JPG")
            let f2 = cardDir.appendingPathComponent("DSCF0002.JPG")
            let f3 = cardDir.appendingPathComponent("DSCF0003.JPG")
            try Data("photo1".utf8).write(to: f1)
            try Data("photo2".utf8).write(to: f2)
            try Data("photo3".utf8).write(to: f3)

            // Photo 1: Dec 10 23:15 -> Dec 10
            // Photo 2: Dec 11 02:20 (before 4 AM cutoff!) -> STILL Dec 10!
            // Photo 3: Dec 11 09:00 (after 4 AM cutoff) -> Dec 11!
            let items = [
                ImportPhotoItem(id: "1", baseName: "DSCF0001", rawURL: nil, jpegURL: f1, captureDate: makeDate(year: 2026, month: 12, day: 10, hour: 23, minute: 15), hasEXIFDate: true, totalSizeBytes: 6),
                ImportPhotoItem(id: "2", baseName: "DSCF0002", rawURL: nil, jpegURL: f2, captureDate: makeDate(year: 2026, month: 12, day: 11, hour: 2, minute: 20), hasEXIFDate: true, totalSizeBytes: 6),
                ImportPhotoItem(id: "3", baseName: "DSCF0003", rawURL: nil, jpegURL: f3, captureDate: makeDate(year: 2026, month: 12, day: 11, hour: 9, minute: 0), hasEXIFDate: true, totalSizeBytes: 6)
            ]

            let defaultSplits = ImportGroupingEngine.defaultSplitIndices(for: items, cutoffHour: 4, calendar: cal)
            #expect(defaultSplits == [2]) // Photos 1 & 2 grouped together; Photo 3 starts group 2

            // Merge all into one multi-day trip with custom description
            let mergedGroups = ImportGroupingEngine.buildGroups(
                items: items,
                splitIndices: [],
                descriptions: ["London Trip"],
                cutoffHour: 4,
                calendar: cal
            )
            #expect(mergedGroups.count == 1)
            #expect(mergedGroups[0].computedFolderName == "2026-12-10 to 11 - London Trip")

            // Execute copy-only import
            let engine = SDCardImportEngine()
            let res1 = await engine.executeCopyImport(groups: mergedGroups, editingRoot: editingRoot) { _ in }
            #expect(res1.allSucceeded)
            #expect(res1.copiedFilesCount == 3)

            // Verify SD card source files are STILL intact (copy-only!)
            #expect(FileManager.default.fileExists(atPath: f1.path))
            #expect(FileManager.default.fileExists(atPath: f2.path))
            #expect(FileManager.default.fileExists(atPath: f3.path))

            // Verify re-running import skips all 3 identical files without duplicating or overwriting!
            let res2 = await engine.executeCopyImport(groups: mergedGroups, editingRoot: editingRoot) { _ in }
            #expect(res2.allSucceeded)
            #expect(res2.copiedFilesCount == 0)
            #expect(res2.skippedIdenticalCount == 3)
        }
    }

    // MARK: - V3 Tests: Pass Counter, Empty Editing Folder Cleanup, Final Library Scanner, & Scroll Date Buckets

    @Test func v3PassCounterHelpersAndFinalPathMirroringStripsPassSuffix() throws {
        #expect(PathMirrorService.passCount(ofFolderName: "10-12-26") == 0)
        #expect(PathMirrorService.passCount(ofFolderName: "10-12-26 1P") == 1)
        #expect(PathMirrorService.passCount(ofFolderName: "10-12-26 2P") == 2)
        #expect(PathMirrorService.passCount(ofFolderName: "2026-12-10 - London 12P") == 12)

        #expect(PathMirrorService.incrementingPassSuffix(ofFolderName: "10-12-26") == "10-12-26 1P")
        #expect(PathMirrorService.incrementingPassSuffix(ofFolderName: "10-12-26 1P") == "10-12-26 2P")
        #expect(PathMirrorService.incrementingPassSuffix(ofFolderName: "10-12-26 2P") == "10-12-26 3P")
        #expect(PathMirrorService.strippingPassSuffix(fromFolderName: "10-12-26 2P") == "10-12-26")
        #expect(PathMirrorService.strippingPassSuffix(fromFolderName: "10-12-26") == "10-12-26")

        let editing = URL(fileURLWithPath: "/Volumes/SSD/EDITING", isDirectory: true)
        let finalRoot = URL(fileURLWithPath: "/Volumes/SSD/FINAL", isDirectory: true)
        let shootPass2 = URL(fileURLWithPath: "/Volumes/SSD/EDITING/Japan_Trip/Day_01 2P", isDirectory: true)

        let mirrored = try PathMirrorService.mirroredFinalDirectory(
            editingRoot: editing,
            finalRoot: finalRoot,
            shootFolder: shootPass2
        )
        #expect(mirrored.standardizedFileURL.path == "/Volumes/SSD/FINAL/Japan_Trip/Day_01")
    }

    @Test func v3BatchExecutionAppendsPassCounterAndDeletesEmptyEditingFolder() async throws {
        try await withTempDirectory { root in
            let editingRoot = root.appendingPathComponent("EDITING", isDirectory: true)
            let finalRoot = root.appendingPathComponent("FINAL", isDirectory: true)
            let shoot = editingRoot.appendingPathComponent("10-12-26", isDirectory: true)
            try FileManager.default.createDirectory(at: shoot, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: finalRoot, withIntermediateDirectories: true)

            let raw1 = shoot.appendingPathComponent("DSCF0001.RAF")
            let jpg1 = shoot.appendingPathComponent("DSCF0001.JPG")
            let raw2 = shoot.appendingPathComponent("DSCF0002.RAF")
            let jpg2 = shoot.appendingPathComponent("DSCF0002.JPG")
            let raw3 = shoot.appendingPathComponent("DSCF0003.RAF")
            let jpg3 = shoot.appendingPathComponent("DSCF0003.JPG")
            try Data("raw1".utf8).write(to: raw1)
            try Data("jpg1".utf8).write(to: jpg1)
            try Data("raw2".utf8).write(to: raw2)
            try Data("jpg2".utf8).write(to: jpg2)
            try Data("raw3".utf8).write(to: raw3)
            try Data("jpg3".utf8).write(to: jpg3)

            let scanner = FolderScanner()
            let engine = BatchExecutionEngine()

            // Pass 1: Keep JPEG Final on shot 1 only; shots 2 & 3 remain -> folder becomes "10-12-26 1P"
            let pairs1 = try scanner.scan(shootFolder: shoot)
            let decisions1: [String: CullFlag] = [pairs1[0].id: .keepJPEG]
            let plan1 = engine.buildPlan(
                shootFolder: shoot,
                editingRoot: editingRoot,
                finalRoot: finalRoot,
                pairs: pairs1,
                decisions: decisions1
            )
            let res1 = await engine.execute(
                plan: plan1,
                decisions: decisions1,
                conflictStrategy: .requireManualResolution,
                editingRoot: editingRoot,
                appendPassCounter: true,
                deleteEmptyEditingFolder: true
            ) { _ in }

            #expect(res1.allSucceeded)
            #expect(res1.movedToFinalCount == 1)
            #expect(!res1.deletedEmptyShootFolder)
            let renamedPass1 = try #require(res1.renamedShootFolderURL)
            #expect(renamedPass1.lastPathComponent == "10-12-26 1P")
            #expect(FileManager.default.fileExists(atPath: renamedPass1.path))
            #expect(FileManager.default.fileExists(atPath: finalRoot.appendingPathComponent("10-12-26/DSCF0001.JPG").path))

            // Pass 2: Keep JPEG Final on shot 2; shot 3 still remains -> folder becomes "10-12-26 2P"
            // and exports to SAME FINAL/10-12-26/ (stripping "1P"!)
            let pairs2 = try scanner.scan(shootFolder: renamedPass1)
            #expect(pairs2.count == 2)
            let decisions2: [String: CullFlag] = [pairs2[0].id: .keepJPEG]
            let plan2 = engine.buildPlan(
                shootFolder: renamedPass1,
                editingRoot: editingRoot,
                finalRoot: finalRoot,
                pairs: pairs2,
                decisions: decisions2
            )
            let res2 = await engine.execute(
                plan: plan2,
                decisions: decisions2,
                conflictStrategy: .requireManualResolution,
                editingRoot: editingRoot,
                appendPassCounter: true,
                deleteEmptyEditingFolder: true
            ) { _ in }

            #expect(res2.allSucceeded)
            #expect(res2.movedToFinalCount == 1)
            #expect(!res2.deletedEmptyShootFolder)
            let renamedPass2 = try #require(res2.renamedShootFolderURL)
            #expect(renamedPass2.lastPathComponent == "10-12-26 2P")
            #expect(FileManager.default.fileExists(atPath: finalRoot.appendingPathComponent("10-12-26/DSCF0002.JPG").path))

            // Pass 3: Keep JPEG Final on final remaining shot 3 -> folder now empty, safely trashed!
            let pairs3 = try scanner.scan(shootFolder: renamedPass2)
            #expect(pairs3.count == 1)
            let decisions3: [String: CullFlag] = [pairs3[0].id: .keepJPEG]
            let plan3 = engine.buildPlan(
                shootFolder: renamedPass2,
                editingRoot: editingRoot,
                finalRoot: finalRoot,
                pairs: pairs3,
                decisions: decisions3
            )
            let res3 = await engine.execute(
                plan: plan3,
                decisions: decisions3,
                conflictStrategy: .requireManualResolution,
                editingRoot: editingRoot,
                appendPassCounter: true,
                deleteEmptyEditingFolder: true
            ) { _ in }

            #expect(res3.allSucceeded)
            #expect(res3.movedToFinalCount == 1)
            #expect(res3.deletedEmptyShootFolder)
            #expect(res3.renamedShootFolderURL == nil)
            #expect(!FileManager.default.fileExists(atPath: renamedPass2.path))
            #expect(FileManager.default.fileExists(atPath: finalRoot.appendingPathComponent("10-12-26/DSCF0003.JPG").path))
            #expect(FileManager.default.fileExists(atPath: editingRoot.path))
        }
    }

    @Test func v3FinalLibraryScannerClassifiesFinalAndMiscPhotosRecursively() async throws {
        try await withTempDirectory { root in
            let finalRoot = root.appendingPathComponent("FINAL", isDirectory: true)
            let dayDir = finalRoot.appendingPathComponent("2026-12-10_Tokyo", isDirectory: true)
            let miscDir = dayDir.appendingPathComponent("misc", isDirectory: true)
            try FileManager.default.createDirectory(at: miscDir, withIntermediateDirectories: true)

            let finalPhoto = dayDir.appendingPathComponent("DSCF1001.JPG")
            let miscPhoto = miscDir.appendingPathComponent("DSCF1002.JPG")
            let videoFile = dayDir.appendingPathComponent("DSCF1003.MOV")
            let hiddenFile = dayDir.appendingPathComponent(".DS_Store")

            try Data("finaljpg".utf8).write(to: finalPhoto)
            try Data("miscjpg".utf8).write(to: miscPhoto)
            try Data("video".utf8).write(to: videoFile)
            try Data("hidden".utf8).write(to: hiddenFile)

            let scanner = FinalLibraryScanner()
            let items = await scanner.scanLibrary(finalRoot: finalRoot) { _ in }

            #expect(items.count == 2)
            let finalItem = try #require(items.first(where: { $0.baseName == "DSCF1001" }))
            let miscItem = try #require(items.first(where: { $0.baseName == "DSCF1002" }))

            #expect(!finalItem.isMisc)
            #expect(finalItem.shootFolderLabel == "2026-12-10_Tokyo")
            #expect(miscItem.isMisc)
            #expect(miscItem.shootFolderLabel == "2026-12-10_Tokyo")
        }
    }

    @Test func v3ImportScrollDateBucketsGroupByCustomSpanAndSkipEmptyGaps() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current

        func makeItem(_ id: String, year: Int, month: Int, day: Int) -> ImportPhotoItem {
            let date = cal.date(from: DateComponents(year: year, month: month, day: day, hour: 14, minute: 0))!
            return ImportPhotoItem(
                id: id,
                baseName: id,
                rawURL: nil,
                jpegURL: URL(fileURLWithPath: "/tmp/\(id).JPG"),
                captureDate: date,
                hasEXIFDate: true,
                totalSizeBytes: 100
            )
        }

        // Photos on Dec 1, Dec 2, Dec 3 (fit inside first 3-day bucket Dec 1..3),
        // then a gap until Dec 10 and Dec 12 (fit inside second 3-day bucket Dec 10..12)
        let items = [
            makeItem("A", year: 2026, month: 12, day: 1),
            makeItem("B", year: 2026, month: 12, day: 2),
            makeItem("C", year: 2026, month: 12, day: 3),
            makeItem("D", year: 2026, month: 12, day: 10),
            makeItem("E", year: 2026, month: 12, day: 12)
        ]

        let buckets3d = ImportGroupingEngine.buildScrollDateBuckets(for: items, cutoffHour: 4, spanDays: 3, calendar: cal)
        #expect(buckets3d.count == 2)
        #expect(buckets3d[0].startDayKey == "2026-12-01")
        #expect(buckets3d[0].endDayKey == "2026-12-03")
        #expect(buckets3d[0].itemCount == 3)
        #expect(buckets3d[1].startDayKey == "2026-12-10")
        #expect(buckets3d[1].endDayKey == "2026-12-12")
        #expect(buckets3d[1].itemCount == 2)

        let buckets1d = ImportGroupingEngine.buildScrollDateBuckets(for: items, cutoffHour: 4, spanDays: 1, calendar: cal)
        #expect(buckets1d.count == 5)
    }

    // MARK: - V3.1 Tests: Strict Image Allowlist, Visible EDITING/jpegs/ Architecture, Chronological Renaming & Full-Screen

    @Test func v31StrictImageAllowlistExcludesVideosAndSidecarsAtScanAndCopy() async throws {
        try await withTempDirectory { root in
            let card = root.appendingPathComponent("SD_CARD/DCIM/100_FUJI", isDirectory: true)
            let editingRoot = root.appendingPathComponent("EDITING", isDirectory: true)
            try FileManager.default.createDirectory(at: card, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: editingRoot, withIntermediateDirectories: true)

            let mixedFiles = [
                "DSCF0001.RAF", "DSCF0001.JPG",
                "DSCF0002.raf", "DSCF0002.jpeg",
                "DSCF0003.MOV", "DSCF0003.mov",
                "DSCF0004.MP4", "DSCF0005.M4V",
                "DSCF0006.AVI", "DSCF0007.MTS",
                "DSCF0008.THM", "DSCF0001.XMP",
                "NOTES.TXT", "._DSCF0001.RAF"
            ]
            for (idx, name) in mixedFiles.enumerated() {
                try Data("payload-\(idx)-\(name)".utf8).write(to: card.appendingPathComponent(name))
            }

            // 1. Verify scanner ONLY surfaces strictly allowlisted image extensions
            let scanned = await SDCardScanner().scanSource(at: card)
            #expect(scanned.count == 2)
            #expect(scanned.map(\.baseName) == ["DSCF0001", "DSCF0002"])

            // 2. Verify copy stage ALSO enforces strict allowlist even if a caller manually passes .MOV / .XMP URLs!
            let bogusVideo = card.appendingPathComponent("DSCF0003.MOV")
            let bogusSidecar = card.appendingPathComponent("DSCF0001.XMP")
            let poisonedItem = ImportPhotoItem(
                id: "poison",
                baseName: "DSCF0003",
                rawURL: bogusVideo,
                jpegURL: bogusSidecar,
                captureDate: Date(),
                hasEXIFDate: false,
                totalSizeBytes: 20
            )
            let group = ImportGroupSection(
                groupIndex: 0,
                startIndex: 0,
                endIndex: 3,
                items: scanned + [poisonedItem],
                dateRangeLabel: "2026-12-10",
                customDescription: "",
                computedFolderName: "2026-12-10"
            )

            let result = await SDCardImportEngine().executeCopyImport(
                groups: [group],
                editingRoot: editingRoot,
                renameMode: .keepOriginal
            ) { _ in }

            #expect(result.allSucceeded)
            #expect(result.copiedFilesCount == 4) // ONLY the 2 RAFs + 2 JPG/JPEGs!
            let copiedRAWs = try FileManager.default.contentsOfDirectory(
                at: editingRoot.appendingPathComponent("2026-12-10"),
                includingPropertiesForKeys: nil
            ).map(\.lastPathComponent).sorted()
            let copiedJPEGs = try FileManager.default.contentsOfDirectory(
                at: editingRoot.appendingPathComponent("jpegs/2026-12-10"),
                includingPropertiesForKeys: nil
            ).map(\.lastPathComponent).sorted()

            #expect(copiedRAWs == ["DSCF0001.RAF", "DSCF0002.raf"])
            #expect(copiedJPEGs == ["DSCF0001.JPG", "DSCF0002.jpeg"])
        }
    }

    @Test func v31MirroredJpegsTreePairingCountsKeepBothPersistenceAndPruning() async throws {
        try await withTempDirectory { root in
            let editingRoot = root.appendingPathComponent("EDITING", isDirectory: true)
            let finalRoot = root.appendingPathComponent("FINAL", isDirectory: true)
            let nestedShoot = editingRoot.appendingPathComponent("Japan_Trip/Day_01", isDirectory: true)
            let mirroredJPEGDir = editingRoot.appendingPathComponent("jpegs/Japan_Trip/Day_01", isDirectory: true)
            let legacyShoot = editingRoot.appendingPathComponent("Legacy_Shoot", isDirectory: true)

            try FileManager.default.createDirectory(at: nestedShoot, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: mirroredJPEGDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: legacyShoot, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: finalRoot, withIntermediateDirectories: true)

            // Mirrored RAW+JPEG shoot (2 pairs)
            try Data("raw1".utf8).write(to: nestedShoot.appendingPathComponent("1 - Day_01.RAF"))
            try Data("jpg1".utf8).write(to: mirroredJPEGDir.appendingPathComponent("1 - Day_01.JPG"))
            try Data("raw2".utf8).write(to: nestedShoot.appendingPathComponent("2 - Day_01.RAF"))
            try Data("jpg2".utf8).write(to: mirroredJPEGDir.appendingPathComponent("2 - Day_01.JPG"))

            // Legacy in-place shoot (1 RAW + 1 legacy JPEG directly inside shoot folder)
            try Data("legacyraw".utf8).write(to: legacyShoot.appendingPathComponent("DSCF0100.RAF"))
            try Data("legacyjpg".utf8).write(to: legacyShoot.appendingPathComponent("DSCF0100.JPG"))

            let scanner = FolderScanner()

            // 1. `EDITING/jpegs/` must be completely excluded from candidate shoot folders!
            let summaries = scanner.listCandidateShootFolderSummaries(inside: editingRoot)
            let relPaths = summaries.map(\.relativePath)
            #expect(!relPaths.contains(where: { $0.lowercased().hasPrefix("jpegs") }))
            let daySummary = try #require(summaries.first(where: { $0.relativePath == "Japan_Trip/Day_01" }))
            #expect(daySummary.rawCount == 2)
            #expect(daySummary.jpegCount == 2)
            #expect(!daySummary.hasZeroJPEGs)

            // 2. Paired loading pairs RAWs from EDITING/<rel>/ with JPEGs from EDITING/jpegs/<rel>/
            let pairs = try scanner.scan(shootFolder: nestedShoot, editingRoot: editingRoot)
            #expect(pairs.count == 2)
            #expect(pairs.allSatisfy { $0.pairType == .paired })

            // 3. Keep Both on already-mirrored pair performs ZERO file moves and persists confirmed Keep Both in .cull_state.json
            let engine = BatchExecutionEngine()
            let decisions1: [String: CullFlag] = [
                pairs[0].id: .keepBoth,
                pairs[1].id: .keepRAW
            ]
            let plan1 = engine.buildPlan(
                shootFolder: nestedShoot,
                editingRoot: editingRoot,
                finalRoot: finalRoot,
                pairs: pairs,
                decisions: decisions1
            )
            #expect(plan1.jpegsAlreadyMirroredKeepBothCount == 1)
            #expect(plan1.jpegsMovingToLocalJPEGCount == 0)

            let res1 = await engine.execute(
                plan: plan1,
                decisions: decisions1,
                conflictStrategy: .requireManualResolution,
                editingRoot: editingRoot,
                appendPassCounter: false,
                deleteEmptyEditingFolder: false
            ) { _ in }

            #expect(res1.allSucceeded)
            #expect(res1.movedToLocalJPEGCount == 0)
            #expect(res1.confirmedKeepBothCount == 1)
            #expect(FileManager.default.fileExists(atPath: mirroredJPEGDir.appendingPathComponent("1 - Day_01.JPG").path))
            #expect(!FileManager.default.fileExists(atPath: mirroredJPEGDir.appendingPathComponent("2 - Day_01.JPG").path))

            // Reloading .cull_state.json preserves confirmed Keep Both rather than resetting to unreviewed!
            let pairsAfter1 = try scanner.scan(shootFolder: nestedShoot, editingRoot: editingRoot)
            let reloadedState = CullStatePersistence().loadState(from: nestedShoot, validPairs: pairsAfter1)
            #expect(reloadedState.decisions.isEmpty)
            #expect(reloadedState.confirmedKeepBoth == Set([pairs[0].id]))

            // 4. Now flag the remaining paired shot as Keep RAW Only -> empties EDITING/jpegs/Japan_Trip/Day_01
            //    and prunes BOTH Day_01 and Japan_Trip inside EDITING/jpegs/, while keeping EDITING/jpegs/ intact!
            let decisions2: [String: CullFlag] = [pairsAfter1[0].id: .keepRAW]
            let plan2 = engine.buildPlan(
                shootFolder: nestedShoot,
                editingRoot: editingRoot,
                finalRoot: finalRoot,
                pairs: pairsAfter1,
                decisions: decisions2
            )
            let res2 = await engine.execute(
                plan: plan2,
                decisions: decisions2,
                existingConfirmedKeepBoth: reloadedState.confirmedKeepBoth,
                conflictStrategy: .requireManualResolution,
                editingRoot: editingRoot,
                appendPassCounter: false,
                deleteEmptyEditingFolder: false
            ) { _ in }

            #expect(res2.allSucceeded)
            #expect(!FileManager.default.fileExists(atPath: mirroredJPEGDir.path))
            #expect(!FileManager.default.fileExists(atPath: editingRoot.appendingPathComponent("jpegs/Japan_Trip").path))
            #expect(FileManager.default.fileExists(atPath: editingRoot.appendingPathComponent("jpegs").path))

            // Folder summary now shows 2 RAW, 0 JPG -> pastel green hasZeroJPEGs == true!
            let summariesAfter = scanner.listCandidateShootFolderSummaries(inside: editingRoot)
            let updatedDaySummary = try #require(summariesAfter.first(where: { $0.relativePath == "Japan_Trip/Day_01" }))
            #expect(updatedDaySummary.rawCount == 2)
            #expect(updatedDaySummary.jpegCount == 0)
            #expect(updatedDaySummary.hasZeroJPEGs)

            // 5. Legacy Keep Both moves legacy in-place JPEG into EDITING/jpegs/Legacy_Shoot/
            let legacyPairs = try scanner.scan(shootFolder: legacyShoot, editingRoot: editingRoot)
            #expect(legacyPairs.count == 1)
            #expect(legacyPairs[0].pairType == .paired)
            let legacyPlan = engine.buildPlan(
                shootFolder: legacyShoot,
                editingRoot: editingRoot,
                finalRoot: finalRoot,
                pairs: legacyPairs,
                decisions: [legacyPairs[0].id: .keepBoth]
            )
            #expect(legacyPlan.jpegsMovingToLocalJPEGCount == 1)
            let legacyRes = await engine.execute(
                plan: legacyPlan,
                decisions: [legacyPairs[0].id: .keepBoth],
                conflictStrategy: .requireManualResolution,
                editingRoot: editingRoot
            ) { _ in }
            #expect(legacyRes.allSucceeded)
            #expect(legacyRes.movedToLocalJPEGCount == 1)
            #expect(FileManager.default.fileExists(atPath: editingRoot.appendingPathComponent("jpegs/Legacy_Shoot/DSCF0100.JPG").path))
            #expect(!FileManager.default.fileExists(atPath: legacyShoot.appendingPathComponent("DSCF0100.JPG").path))
        }
    }

    @Test func v31ChronologicalAutoRenamingNaturalSortAndAppendContinuation() async throws {
        try await withTempDirectory { root in
            let cardDir = root.appendingPathComponent("SD_CARD", isDirectory: true)
            let editingRoot = root.appendingPathComponent("EDITING", isDirectory: true)
            try FileManager.default.createDirectory(at: cardDir, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: editingRoot, withIntermediateDirectories: true)

            let baseDate = Date(timeIntervalSince1970: 1_765_324_800)

            // Create 10 pairs so we test natural sorting (2 before 10) + chronological sorting
            var batch1Items: [ImportPhotoItem] = []
            for i in 1...10 {
                let name = String(format: "DSCF%04d", 2000 - i) // reverse filename order vs timestamp!
                let rawURL = cardDir.appendingPathComponent("\(name).RAF")
                let jpgURL = cardDir.appendingPathComponent("\(name).JPG")
                try Data("raw-batch1-\(i)".utf8).write(to: rawURL)
                try Data("jpg-batch1-\(i)".utf8).write(to: jpgURL)
                batch1Items.append(
                    ImportPhotoItem(
                        id: "b1-\(i)",
                        baseName: name,
                        rawURL: rawURL,
                        jpegURL: jpgURL,
                        captureDate: baseDate.addingTimeInterval(Double(i * 10)),
                        hasEXIFDate: true,
                        totalSizeBytes: 30
                    )
                )
            }

            let folderName = "2026-12-10 - London"
            let group1 = ImportGroupSection(
                groupIndex: 0,
                startIndex: 0,
                endIndex: batch1Items.count,
                items: batch1Items.reversed(), // Intentionally unsorted input
                dateRangeLabel: "2026-12-10",
                customDescription: "London",
                computedFolderName: folderName
            )

            let engine = SDCardImportEngine()
            let res1 = await engine.executeCopyImport(
                groups: [group1],
                editingRoot: editingRoot,
                renameMode: .numberFirst,
                zeroPadNumbers: false
            ) { _ in }
            #expect(res1.allSucceeded)
            #expect(res1.copiedFilesCount == 20)

            // Verify FolderScanner sorts naturally: "1 - 2026-12-10 - London", "2 - ...", ..., "10 - ..."
            let shootDir = editingRoot.appendingPathComponent(folderName, isDirectory: true)
            let scanned1 = try FolderScanner().scan(shootFolder: shootDir, editingRoot: editingRoot)
            #expect(scanned1.count == 10)
            #expect(scanned1[0].baseName == "1 - \(folderName)")
            #expect(scanned1[1].baseName == "2 - \(folderName)")
            #expect(scanned1[9].baseName == "10 - \(folderName)")
            #expect(scanned1.allSatisfy { $0.pairType == .paired })

            // Verify appending a second batch continues cleanly at 11!
            let extraRAW = cardDir.appendingPathComponent("DSCF9999.RAF")
            let extraJPG = cardDir.appendingPathComponent("DSCF9999.JPG")
            try Data("raw-batch2-11".utf8).write(to: extraRAW)
            try Data("jpg-batch2-11".utf8).write(to: extraJPG)
            let batch2Item = ImportPhotoItem(
                id: "b2-11",
                baseName: "DSCF9999",
                rawURL: extraRAW,
                jpegURL: extraJPG,
                captureDate: baseDate.addingTimeInterval(500),
                hasEXIFDate: true,
                totalSizeBytes: 30
            )
            let group2 = ImportGroupSection(
                groupIndex: 0,
                startIndex: 0,
                endIndex: 1,
                items: [batch2Item],
                dateRangeLabel: "2026-12-10",
                customDescription: "London",
                computedFolderName: folderName
            )
            let res2 = await engine.executeCopyImport(
                groups: [group2],
                editingRoot: editingRoot,
                renameMode: .numberFirst,
                zeroPadNumbers: false
            ) { _ in }
            #expect(res2.allSucceeded)
            #expect(res2.copiedFilesCount == 2)
            #expect(FileManager.default.fileExists(atPath: shootDir.appendingPathComponent("11 - \(folderName).RAF").path))
            #expect(FileManager.default.fileExists(atPath: editingRoot.appendingPathComponent("jpegs/\(folderName)/11 - \(folderName).JPG").path))

            // Verify Folder Name First + Zero-Pad formatting helpers
            let paddedName = ImportNamingEngine.formattedBaseName(
                sequenceNumber: 7,
                maxSequenceInFolder: 42,
                folderName: "2026-12-10",
                originalBaseName: "DSCF0007",
                mode: .folderNameFirst,
                zeroPad: true
            )
            #expect(paddedName == "2026-12-10 - 007")
        }
    }

    @MainActor
    @Test func v31TwoTierFullScreenAndLibraryFilmstripShortcuts() throws {
        let suiteName = "FujiCullTest.v31FullScreen.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let vm = CullingViewModel(bookmarkStore: BookmarkStore(defaults: defaults))

        // Tier 1 Maximize Viewer (`F`) hides chrome and restores cleanly on `Esc`
        #expect(!vm.isMaximizedViewer)
        #expect(!vm.isFullCanvasChromeHidden)
        #expect(vm.handleKeyDown(keyCode: 3, modifiers: [], characters: "f"))
        #expect(vm.isMaximizedViewer)
        #expect(vm.isFullCanvasChromeHidden)
        #expect(vm.handleKeyDown(keyCode: 53, modifiers: [], characters: nil)) // Escape
        #expect(!vm.isMaximizedViewer)
        #expect(!vm.isFullCanvasChromeHidden)

        // Bottom filmstrip toggle (`B`) works in Cull view AND Library view
        #expect(vm.isFilmstripExpanded)
        #expect(vm.handleKeyDown(keyCode: 11, modifiers: [], characters: "b"))
        #expect(!vm.isFilmstripExpanded)

        vm.setLibraryMode(true)
        #expect(vm.libraryViewModel.isFilmstripVisible)
        #expect(vm.handleKeyDown(keyCode: 11, modifiers: [], characters: "b"))
        #expect(!vm.libraryViewModel.isFilmstripVisible)

        // Maximize Viewer (`F`) also works cleanly inside Library view
        #expect(vm.handleKeyDown(keyCode: 3, modifiers: [], characters: "f"))
        #expect(vm.isMaximizedViewer)
        #expect(vm.handleKeyDown(keyCode: 53, modifiers: [], characters: nil))
        #expect(!vm.isMaximizedViewer)
    }

    // MARK: - V3.2 Tests: Debounced Date Roller, Unified EDITING/ Workspace & 50% Fit Zoom

    @MainActor
    @Test func v32DateRollerDebouncesGridReloadsAndCommitsImmediatelyFromCalendar() async throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current

        func makeItem(_ id: String, day: Int) -> ImportPhotoItem {
            let d = cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: 12))!
            return ImportPhotoItem(
                id: id,
                baseName: id,
                rawURL: nil,
                jpegURL: URL(fileURLWithPath: "/tmp/\(id).JPG"),
                captureDate: d,
                hasEXIFDate: true,
                totalSizeBytes: 100
            )
        }

        let vm = SDCardImportViewModel(
            editingRoot: nil,
            dayCutoffHour: 4,
            scrollSpanDays: 1,
            imagePipeline: ImageCachePipeline(),
            onDayCutoffChanged: { _ in }
        )
        vm.allScannedItems = [
            makeItem("A", day: 1),
            makeItem("B", day: 5),
            makeItem("C", day: 10)
        ]

        let buckets = vm.scrollBuckets
        #expect(buckets.count == 3)
        #expect(vm.rollerDateID == nil)
        #expect(vm.committedDateID == nil)

        // Rapidly step through intermediate dates: rollerDateID updates immediately, committedDateID does NOT reload yet!
        vm.setRollerDateID(buckets[0].id, immediate: false)
        #expect(vm.rollerDateID == buckets[0].id)
        #expect(vm.committedDateID == nil)

        vm.setRollerDateID(buckets[1].id, immediate: false)
        #expect(vm.rollerDateID == buckets[1].id)
        #expect(vm.committedDateID == nil)

        // Wait past 200ms debounce -> settles directly to bucket 1 (skipping bucket 0 entirely!)
        try await Task.sleep(nanoseconds: 280_000_000)
        #expect(vm.committedDateID == buckets[1].id)
        #expect(vm.filteredStep1Items.map(\.id) == ["B"])

        // Calendar jump commits IMMEDIATELY with zero debounce wait!
        vm.jumpRollerToDayKey("2026-12-10")
        #expect(vm.rollerDateID == buckets[2].id)
        #expect(vm.committedDateID == buckets[2].id)
        #expect(vm.filteredStep1Items.map(\.id) == ["C"])
    }

    @MainActor
    @Test func v32UnifiedEditingRootLoadsAllFoldersWithMultiSelectJpegsFilterAndMultiFolderExecution() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FujiCullTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        do {
            let editingRoot = root.appendingPathComponent("EDITING", isDirectory: true)
            let finalRoot = root.appendingPathComponent("FINAL", isDirectory: true)

            let shootA = editingRoot.appendingPathComponent("2026-12-10", isDirectory: true)
            let shootAJPEGs = editingRoot.appendingPathComponent("jpegs/2026-12-10", isDirectory: true)
            let shootB = editingRoot.appendingPathComponent("2026-12-11", isDirectory: true) // RAW-only -> 0 JPEGs (pastel green!)
            let shootC = editingRoot.appendingPathComponent("Japan_Trip/Day_01", isDirectory: true)
            let shootCJPEGs = editingRoot.appendingPathComponent("jpegs/Japan_Trip/Day_01", isDirectory: true)

            for dir in [finalRoot, shootA, shootAJPEGs, shootB, shootC, shootCJPEGs] {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            }

            try Data("rawA".utf8).write(to: shootA.appendingPathComponent("DSCF0001.RAF"))
            try Data("jpgA".utf8).write(to: shootAJPEGs.appendingPathComponent("DSCF0001.JPG"))
            try Data("rawB".utf8).write(to: shootB.appendingPathComponent("DSCF0001.RAF")) // Same filename in different shoot!
            try Data("rawC".utf8).write(to: shootC.appendingPathComponent("DSCF0002.RAF"))
            try Data("jpgC".utf8).write(to: shootCJPEGs.appendingPathComponent("DSCF0002.JPG"))

            let suiteName = "FujiCullTest.v32Unified.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suiteName)!
            defer { defaults.removePersistentDomain(forName: suiteName) }

            let vm = CullingViewModel(bookmarkStore: BookmarkStore(defaults: defaults))
            vm.setFinalRoot(finalRoot)
            vm.setEditingRoot(editingRoot)

            // 1. Immediately loads entire EDITING/ root (excluding EDITING/jpegs/) with zero filename ID collision!
            #expect(vm.selectedFolderPaths.isEmpty)
            #expect(vm.allWorkspacePairs.count == 3)
            #expect(vm.pairs.count == 3)
            #expect(vm.candidateShootSummaries.count == 4) // 2026-12-10, 2026-12-11, Japan_Trip, Japan_Trip/Day_01

            let summaryB = try #require(vm.candidateShootSummaries.first(where: { $0.relativePath == "2026-12-11" }))
            #expect(summaryB.rawCount == 1)
            #expect(summaryB.jpegCount == 0)
            #expect(summaryB.hasZeroJPEGs)

            // 2. Editing JPEGs browse filter shows ONLY shots with a companion JPEG (2 of 3)
            vm.setEditingMediaFilter(.jpegsOnly)
            #expect(vm.pairs.count == 2)
            #expect(vm.pairs.allSatisfy { $0.hasJPEG })
            vm.setEditingMediaFilter(.all)
            #expect(vm.pairs.count == 3)

            // 3. Multi-select specific folders (A + C)
            vm.selectSingleFolder(relativePath: "2026-12-10")
            #expect(vm.pairs.count == 1)
            vm.toggleFolderSelection(relativePath: "Japan_Trip/Day_01")
            #expect(vm.selectedFolderPaths == Set(["2026-12-10", "Japan_Trip/Day_01"]))
            #expect(vm.pairs.count == 2)

            // 4. Stage Keep JPEG Final on BOTH shots across two different folders
            vm.autoAdvanceOnFlag = false
            let pairA = try #require(vm.pairs.first(where: { $0.relativeFolderPath == "2026-12-10" }))
            let pairC = try #require(vm.pairs.first(where: { $0.relativeFolderPath == "Japan_Trip/Day_01" }))

            vm.selectPair(id: pairA.id)
            vm.stageFlag(.keepJPEG)
            vm.selectPair(id: pairC.id)
            vm.stageFlag(.keepJPEG)

            // Each folder's own `.cull_state.json` exists independently
            #expect(FileManager.default.fileExists(atPath: shootA.appendingPathComponent(".cull_state.json").path))
            #expect(FileManager.default.fileExists(atPath: shootC.appendingPathComponent(".cull_state.json").path))

            // Switching to All Folders reflects the exact same staged state!
            vm.selectAllEditingFolders()
            #expect(vm.pendingActionCount == 2)
            #expect(vm.decisions[pairA.id] == .keepJPEG)
            #expect(vm.decisions[pairC.id] == .keepJPEG)

            // 5. Build & execute multi-folder plan -> each photo mirrors to its own FINAL/<relativePath>/!
            let multiPlan = vm.executionEngine.buildMultiFolderPlan(
                editingRoot: editingRoot,
                finalRoot: finalRoot,
                pairs: vm.pairs,
                decisions: vm.decisions
            )
            #expect(multiPlan.isMultiFolder)
            #expect(multiPlan.folderPlans.count == 2)

            let result = await vm.executionEngine.executeMultiFolder(
                plan: multiPlan,
                allPairs: vm.allWorkspacePairs,
                decisions: vm.decisions,
                conflictStrategy: .requireManualResolution,
                editingRoot: editingRoot,
                appendPassCounter: false,
                deleteEmptyEditingFolder: false
            ) { _ in }

            #expect(result.allSucceeded)
            #expect(result.movedToFinalCount == 2)
            #expect(FileManager.default.fileExists(atPath: finalRoot.appendingPathComponent("2026-12-10/DSCF0001.JPG").path))
            #expect(FileManager.default.fileExists(atPath: finalRoot.appendingPathComponent("Japan_Trip/Day_01/DSCF0002.JPG").path))
            // Both emptied mirrored JPEG folders were pruned while EDITING/jpegs/ remains intact
            #expect(!FileManager.default.fileExists(atPath: shootAJPEGs.path))
            #expect(!FileManager.default.fileExists(atPath: shootCJPEGs.path))
            #expect(FileManager.default.fileExists(atPath: editingRoot.appendingPathComponent("jpegs").path))
        }
    }

    @MainActor
    @Test func v32ZoomOutTo50PercentFitEverywhereAndLibraryZoomControls() throws {
        let fitScale: CGFloat = 0.40
        let minAllowed = ViewportTransform.minAllowedScale(forFitScale: fitScale)
        #expect(abs(minAllowed - 0.20) < 0.0001)

        // Stepping zoomOut from Fit goes below 1.0× Fit all the way to 50% of Fit and centers pan!
        var transform = ViewportTransform.fit
        for _ in 0..<10 {
            transform = transform.zoomedOut(fitScale: fitScale)
        }
        #expect(!transform.isFitToView)
        #expect(abs(transform.scale - 0.20) < 0.0001)
        #expect(transform.focalPoint == CGPoint(x: 0.5, y: 0.5))
        #expect(transform.displayLabel(forFitScale: fitScale) == "50% Fit")

        // Verify CullingViewModel zoomOut from Fit works down to 50% Fit
        let suiteName = "FujiCullTest.v32Zoom.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let vm = CullingViewModel(bookmarkStore: BookmarkStore(defaults: defaults))
        vm.activeFitScale = fitScale
        vm.zoomOut()
        #expect(!vm.rawTransform.isFitToView)
        #expect(vm.rawTransform.scale < fitScale)
        #expect(vm.rawTransform.scale >= minAllowed)
        #expect(vm.rawTransform.focalPoint == CGPoint(x: 0.5, y: 0.5))
        // Split mirror sync keeps JPEG transform identical at sub-Fit zoom
        #expect(vm.jpegTransform == vm.rawTransform)

        // Verify FinalLibraryViewModel zoomOut/zoomIn/toggleFit works down to 50% Fit
        vm.libraryViewModel.activeLightboxFitScale = fitScale
        vm.libraryViewModel.zoomOutLightbox()
        #expect(!vm.libraryViewModel.lightboxTransform.isFitToView)
        #expect(vm.libraryViewModel.lightboxTransform.scale < fitScale)
        #expect(vm.libraryViewModel.lightboxTransform.focalPoint == CGPoint(x: 0.5, y: 0.5))

        vm.libraryViewModel.toggleLightboxFitAndOneToOne()
        #expect(vm.libraryViewModel.lightboxTransform.isFitToView)
        vm.libraryViewModel.toggleLightboxFitAndOneToOne()
        #expect(vm.libraryViewModel.lightboxTransform == .oneToOne)
    }

    // MARK: - V3.3 Tests: Compact Dates, Rename & Merge, Overlap Merge, Filtered Auto-Advance, Cmd+R, Focus & Decode Isolation

    @Test func v33CompactDateRangeFormattingParsingOverlapAndFlexibleUserDateParsing() throws {
        // 1. All four compact formatting rules
        #expect(ShootDateRangeFormatter.format(startDayKey: "2026-10-01", endDayKey: "2026-10-01") == "2026-10-01")
        #expect(ShootDateRangeFormatter.format(startDayKey: "2026-10-07", endDayKey: "2026-10-08") == "2026-10-07 to 08")
        #expect(ShootDateRangeFormatter.format(startDayKey: "2026-09-27", endDayKey: "2026-09-28") == "2026-09-27 to 28")
        #expect(ShootDateRangeFormatter.format(startDayKey: "2026-11-29", endDayKey: "2026-12-01") == "2026-11-29 to 12-01")
        #expect(ShootDateRangeFormatter.format(startDayKey: "2026-12-30", endDayKey: "2027-01-02") == "2026-12-30 to 2027-01-02")

        // 2. Parsing all four formats + descriptions + pass suffixes
        let pSingle = try #require(ShootDateRangeFormatter.parse(folderName: "2026-10-01 - Morning Walk 2P"))
        #expect(pSingle.startDayKey == "2026-10-01")
        #expect(pSingle.endDayKey == "2026-10-01")
        #expect(pSingle.customDescription == "Morning Walk")
        #expect(pSingle.passCount == 2)

        let pSameMonth = try #require(ShootDateRangeFormatter.parse(folderName: "2026-10-07 to 08 - Kyoto"))
        #expect(pSameMonth.startDayKey == "2026-10-07")
        #expect(pSameMonth.endDayKey == "2026-10-08")
        #expect(pSameMonth.customDescription == "Kyoto")
        #expect(pSameMonth.passCount == 0)

        let pCrossMonth = try #require(ShootDateRangeFormatter.parse(folderName: "2026-11-29 to 12-01 - Roadtrip 1P"))
        #expect(pCrossMonth.startDayKey == "2026-11-29")
        #expect(pCrossMonth.endDayKey == "2026-12-01")
        #expect(pCrossMonth.customDescription == "Roadtrip")
        #expect(pCrossMonth.passCount == 1)

        let pCrossYear = try #require(ShootDateRangeFormatter.parse(folderName: "2026-12-30 to 2027-01-02"))
        #expect(pCrossYear.startDayKey == "2026-12-30")
        #expect(pCrossYear.endDayKey == "2027-01-02")
        #expect(pCrossYear.customDescription == "")

        // 3. Overlap detection
        #expect(ShootDateRangeFormatter.rangesOverlap(startA: "2026-10-07", endA: "2026-10-08", startB: "2026-10-08", endB: "2026-10-10"))
        #expect(!ShootDateRangeFormatter.rangesOverlap(startA: "2026-10-07", endA: "2026-10-08", startB: "2026-10-09", endB: "2026-10-10"))

        // 4. Flexible typed date inputs (`DD/MM/YYYY`, `D/M/YYYY`, `YYYY-MM-DD`, invalid rejection)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        let d1 = try #require(ShootDateRangeFormatter.parseFlexibleUserDate("07/10/2026", calendar: cal))
        let d2 = try #require(ShootDateRangeFormatter.parseFlexibleUserDate("7/10/2026", calendar: cal))
        let d3 = try #require(ShootDateRangeFormatter.parseFlexibleUserDate("2026-10-07", calendar: cal))
        #expect(cal.isDate(d1, inSameDayAs: d2))
        #expect(cal.isDate(d2, inSameDayAs: d3))
        #expect(ShootDateRangeFormatter.parseFlexibleUserDate("31/02/2026", calendar: cal) == nil)
        #expect(ShootDateRangeFormatter.parseFlexibleUserDate("not-a-date", calendar: cal) == nil)
    }

    @Test func v33PostImportRenameSyncsEditingJpegsFinalFilesAndCullState() async throws {
        try await withTempDirectory { root in
            let editingRoot = root.appendingPathComponent("EDITING", isDirectory: true)
            let finalRoot = root.appendingPathComponent("FINAL", isDirectory: true)
            let oldShoot = editingRoot.appendingPathComponent("2026-10-07", isDirectory: true)
            let oldJPEGs = editingRoot.appendingPathComponent("jpegs/2026-10-07", isDirectory: true)
            let oldFinal = finalRoot.appendingPathComponent("2026-10-07", isDirectory: true)
            let oldMisc = oldFinal.appendingPathComponent("misc", isDirectory: true)
            let existingCollision = editingRoot.appendingPathComponent("2026-10-07 - Taken", isDirectory: true)

            for dir in [oldShoot, oldJPEGs, oldFinal, oldMisc, existingCollision] {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            }

            try Data("raw1".utf8).write(to: oldShoot.appendingPathComponent("1 - 2026-10-07.RAF"))
            try Data("jpg1".utf8).write(to: oldJPEGs.appendingPathComponent("1 - 2026-10-07.JPG"))
            try Data("raw2".utf8).write(to: oldShoot.appendingPathComponent("2 - 2026-10-07.RAF"))
            try Data("jpg2".utf8).write(to: oldJPEGs.appendingPathComponent("2 - 2026-10-07.JPG"))
            try Data("final1".utf8).write(to: oldFinal.appendingPathComponent("1 - 2026-10-07.JPG"))
            try Data("misc2".utf8).write(to: oldMisc.appendingPathComponent("2 - 2026-10-07.JPG"))

            // Persist a staged flag & confirmed Keep Both in `.cull_state.json`
            let persistence = CullStatePersistence()
            try persistence.save(
                decisions: ["1 - 2026-10-07": .keepRAW],
                confirmedKeepBoth: Set(["2 - 2026-10-07"]),
                in: oldShoot
            )

            let service = ShootFolderManagementService()
            #expect(service.folderUsesAutoNaming(shootFolder: oldShoot, editingRoot: editingRoot))

            // Collision aborts cleanly without touching anything
            var collisionCaught = false
            do {
                _ = try await service.renameShootFolder(
                    shootFolder: oldShoot,
                    newFolderName: "2026-10-07 - Taken",
                    editingRoot: editingRoot,
                    finalRoot: finalRoot,
                    renameFilesInside: true,
                    renameMode: .numberFirst,
                    zeroPadNumbers: false
                )
            } catch {
                collisionCaught = true
            }
            #expect(collisionCaught)
            #expect(FileManager.default.fileExists(atPath: oldShoot.path))

            // Valid synchronized rename across EDITING/, EDITING/jpegs/, FINAL/ (+ misc/), files, & .cull_state.json
            let res = try await service.renameShootFolder(
                shootFolder: oldShoot,
                newFolderName: "2026-10-07 - London Walk",
                editingRoot: editingRoot,
                finalRoot: finalRoot,
                renameFilesInside: true,
                renameMode: .numberFirst,
                zeroPadNumbers: false
            )

            #expect(res.newRelativePath == "2026-10-07 - London Walk")
            #expect(res.renamedEditingJPEGsFolder)
            #expect(res.renamedFinalFolder)
            #expect(res.renamedPairCount == 2)
            #expect(res.renamedFinalFileCount == 2)

            let newShoot = editingRoot.appendingPathComponent("2026-10-07 - London Walk", isDirectory: true)
            let newJPEGs = editingRoot.appendingPathComponent("jpegs/2026-10-07 - London Walk", isDirectory: true)
            let newFinal = finalRoot.appendingPathComponent("2026-10-07 - London Walk", isDirectory: true)

            #expect(!FileManager.default.fileExists(atPath: oldShoot.path))
            #expect(FileManager.default.fileExists(atPath: newShoot.appendingPathComponent("1 - 2026-10-07 - London Walk.RAF").path))
            #expect(FileManager.default.fileExists(atPath: newJPEGs.appendingPathComponent("1 - 2026-10-07 - London Walk.JPG").path))
            #expect(FileManager.default.fileExists(atPath: newFinal.appendingPathComponent("1 - 2026-10-07 - London Walk.JPG").path))
            #expect(FileManager.default.fileExists(atPath: newFinal.appendingPathComponent("misc/2 - 2026-10-07 - London Walk.JPG").path))

            let newPairs = try FolderScanner().scan(shootFolder: newShoot, editingRoot: editingRoot)
            let remappedState = persistence.loadState(from: newShoot, validPairs: newPairs)
            #expect(remappedState.decisions[newPairs[0].id] == .keepRAW)
            #expect(remappedState.confirmedKeepBoth.contains(newPairs[1].id))
        }
    }

    @Test func v33PostImportMergeCombinesShootsAcrossAllRootsAndRemapsState() async throws {
        try await withTempDirectory { root in
            let editingRoot = root.appendingPathComponent("EDITING", isDirectory: true)
            let finalRoot = root.appendingPathComponent("FINAL", isDirectory: true)
            let day1 = editingRoot.appendingPathComponent("2026-10-07", isDirectory: true)
            let day1J = editingRoot.appendingPathComponent("jpegs/2026-10-07", isDirectory: true)
            let day1F = finalRoot.appendingPathComponent("2026-10-07", isDirectory: true)
            let day2 = editingRoot.appendingPathComponent("2026-10-08", isDirectory: true)
            let day2J = editingRoot.appendingPathComponent("jpegs/2026-10-08", isDirectory: true)
            let day2FMisc = finalRoot.appendingPathComponent("2026-10-08/misc", isDirectory: true)

            for dir in [day1, day1J, day1F, day2, day2J, day2FMisc] {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            }

            try Data("d1raw".utf8).write(to: day1.appendingPathComponent("1 - 2026-10-07.RAF"))
            try Data("d1jpg".utf8).write(to: day1J.appendingPathComponent("1 - 2026-10-07.JPG"))
            try Data("d1fin".utf8).write(to: day1F.appendingPathComponent("1 - 2026-10-07.JPG"))

            try Data("d2raw".utf8).write(to: day2.appendingPathComponent("1 - 2026-10-08.RAF"))
            try Data("d2jpg".utf8).write(to: day2J.appendingPathComponent("1 - 2026-10-08.JPG"))
            try Data("d2msc".utf8).write(to: day2FMisc.appendingPathComponent("1 - 2026-10-08.JPG"))

            let persistence = CullStatePersistence()
            try persistence.save(decisions: ["1 - 2026-10-07": .keepJPEG], in: day1)
            try persistence.save(decisions: [:], confirmedKeepBoth: Set(["1 - 2026-10-08"]), in: day2)

            let service = ShootFolderManagementService()
            let range = try #require(service.computeCombinedDateRange(for: [day1, day2], editingRoot: editingRoot))
            let mergedName = ShootDateRangeFormatter.buildFolderName(
                startDayKey: range.start,
                endDayKey: range.end,
                customDescription: "Kyoto"
            )
            #expect(mergedName == "2026-10-07 to 08 - Kyoto")

            let mergeRes = try await service.mergeShootFolders(
                sourceFolders: [day1, day2],
                mergedFolderName: mergedName,
                editingRoot: editingRoot,
                finalRoot: finalRoot,
                renumberChronologically: true,
                renameMode: .numberFirst,
                zeroPadNumbers: false
            )

            #expect(mergeRes.movedRAWCount == 2)
            #expect(mergeRes.movedJPEGCount == 2)
            #expect(mergeRes.movedFinalCount == 2)
            #expect(mergeRes.removedSourceFolderCount == 2)

            // Empty source folders cleaned up across EDITING/, EDITING/jpegs/, and FINAL/
            #expect(!FileManager.default.fileExists(atPath: day1.path))
            #expect(!FileManager.default.fileExists(atPath: day2.path))
            #expect(!FileManager.default.fileExists(atPath: day1J.path))
            #expect(!FileManager.default.fileExists(atPath: day2J.path))
            #expect(!FileManager.default.fileExists(atPath: day1F.path))
            #expect(!FileManager.default.fileExists(atPath: finalRoot.appendingPathComponent("2026-10-08").path))

            let mergedShoot = mergeRes.mergedShootFolderURL
            let mergedPairs = try FolderScanner().scan(shootFolder: mergedShoot, editingRoot: editingRoot)
            #expect(mergedPairs.count == 2)
            #expect(mergedPairs.allSatisfy { $0.pairType == .paired })
            #expect(mergedPairs[0].baseName == "1 - 2026-10-07 to 08 - Kyoto")
            #expect(mergedPairs[1].baseName == "2 - 2026-10-07 to 08 - Kyoto")

            // Merged `.cull_state.json` preserved BOTH staged flag and confirmed Keep Both!
            let mergedState = persistence.loadState(from: mergedShoot, validPairs: mergedPairs)
            #expect(mergedState.decisions.values.contains(.keepJPEG))
            #expect(mergedState.confirmedKeepBoth.count == 1)

            // FINAL/ + FINAL/.../misc/ merged cleanly
            let mergedFinal = finalRoot.appendingPathComponent("2026-10-07 to 08 - Kyoto", isDirectory: true)
            #expect(FileManager.default.fileExists(atPath: mergedFinal.path))
            #expect(FileManager.default.fileExists(atPath: mergedFinal.appendingPathComponent("misc").path))
        }
    }

    @Test func v33OverlappingImportDetectionExtendsRangeSkipsDuplicatesAndContinuesNumbering() async throws {
        try await withTempDirectory { root in
            let editingRoot = root.appendingPathComponent("EDITING", isDirectory: true)
            let finalRoot = root.appendingPathComponent("FINAL", isDirectory: true)
            let cardDir = root.appendingPathComponent("SD_CARD", isDirectory: true)

            let existingShoot = editingRoot.appendingPathComponent("2026-10-07 - Street", isDirectory: true)
            let existingJPEGs = editingRoot.appendingPathComponent("jpegs/2026-10-07 - Street", isDirectory: true)
            let existingFinal = finalRoot.appendingPathComponent("2026-10-07 - Street", isDirectory: true)

            for dir in [existingShoot, existingJPEGs, existingFinal, cardDir] {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            }

            // Already imported pair #1 (identical bytes will be on SD card!)
            let dupRAWBytes = Data("duplicate-raw-bytes-001".utf8)
            let dupJPGBytes = Data("duplicate-jpg-bytes-001".utf8)
            try dupRAWBytes.write(to: existingShoot.appendingPathComponent("1 - 2026-10-07 - Street.RAF"))
            try dupJPGBytes.write(to: existingJPEGs.appendingPathComponent("1 - 2026-10-07 - Street.JPG"))
            try Data("final-existing".utf8).write(to: existingFinal.appendingPathComponent("1 - 2026-10-07 - Street.JPG"))

            // SD Card has pair #1 (duplicate from Oct 7) + brand new pair #2 from Oct 8 (extends range!)
            let cardDupRAW = cardDir.appendingPathComponent("DSCF0001.RAF")
            let cardDupJPG = cardDir.appendingPathComponent("DSCF0001.JPG")
            let cardNewRAW = cardDir.appendingPathComponent("DSCF0002.RAF")
            let cardNewJPG = cardDir.appendingPathComponent("DSCF0002.JPG")
            try dupRAWBytes.write(to: cardDupRAW)
            try dupJPGBytes.write(to: cardDupJPG)
            try Data("brand-new-raw-002".utf8).write(to: cardNewRAW)
            try Data("brand-new-jpg-002".utf8).write(to: cardNewJPG)

            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone.current
            let oct7 = cal.date(from: DateComponents(year: 2026, month: 10, day: 7, hour: 15))!
            let oct8 = cal.date(from: DateComponents(year: 2026, month: 10, day: 8, hour: 11))!

            let items = [
                ImportPhotoItem(id: "c1", baseName: "DSCF0001", rawURL: cardDupRAW, jpegURL: cardDupJPG, captureDate: oct7, hasEXIFDate: true, totalSizeBytes: 50),
                ImportPhotoItem(id: "c2", baseName: "DSCF0002", rawURL: cardNewRAW, jpegURL: cardNewJPG, captureDate: oct8, hasEXIFDate: true, totalSizeBytes: 50)
            ]
            let groupID = UUID()
            let groups = ImportGroupingEngine.buildGroups(
                items: items,
                splitIndices: [],
                descriptions: [""],
                groupIDs: [groupID],
                cutoffHour: 4,
                calendar: cal
            )
            #expect(groups.count == 1)
            #expect(groups[0].computedFolderName == "2026-10-07 to 08")

            // 1. Overlap detector catches `2026-10-07 - Street`
            let overlaps = ImportOverlapDetector.detectOverlaps(groups: groups, editingRoot: editingRoot)
            #expect(overlaps.count == 1)
            #expect(overlaps[0].overlappingExistingFolders.map(\.relativePath) == ["2026-10-07 - Street"])

            // 2. Merge into existing folder:
            //    - Extends folder name to `2026-10-07 to 08 - Street` across EDITING/, EDITING/jpegs/, and FINAL/
            //    - Skips the 2 identical duplicate files (DSCF0001 RAF+JPG)
            //    - Continues numbering at `2 - 2026-10-07 to 08 - Street` for DSCF0002!
            let res = await SDCardImportEngine().executeCopyImport(
                groups: groups,
                editingRoot: editingRoot,
                finalRoot: finalRoot,
                renameMode: .numberFirst,
                zeroPadNumbers: false,
                overlapResolutions: [groupID: .mergeIntoExisting(targetFolderURL: existingShoot)]
            ) { _ in }

            #expect(res.allSucceeded)
            #expect(res.copiedFilesCount == 2)
            #expect(res.skippedIdenticalCount == 2)

            let extendedShoot = editingRoot.appendingPathComponent("2026-10-07 to 08 - Street", isDirectory: true)
            let extendedJPEGs = editingRoot.appendingPathComponent("jpegs/2026-10-07 to 08 - Street", isDirectory: true)
            let extendedFinal = finalRoot.appendingPathComponent("2026-10-07 to 08 - Street", isDirectory: true)

            #expect(FileManager.default.fileExists(atPath: extendedShoot.appendingPathComponent("2 - 2026-10-07 to 08 - Street.RAF").path))
            #expect(FileManager.default.fileExists(atPath: extendedJPEGs.appendingPathComponent("2 - 2026-10-07 to 08 - Street.JPG").path))
            #expect(FileManager.default.fileExists(atPath: extendedFinal.appendingPathComponent("1 - 2026-10-07 - Street.JPG").path))
        }
    }

    @MainActor
    @Test func v33FilteredAutoAdvanceNeverSkipsHandlesEmptyFilterAndUndoRestoresFocus() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FujiCullTests-FilterAdv-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let editingRoot = root.appendingPathComponent("EDITING", isDirectory: true)
        let shoot = editingRoot.appendingPathComponent("2026-10-01", isDirectory: true)
        let jpegs = editingRoot.appendingPathComponent("jpegs/2026-10-01", isDirectory: true)
        try FileManager.default.createDirectory(at: shoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: jpegs, withIntermediateDirectories: true)

        for i in 1...4 {
            try Data("r\(i)".utf8).write(to: shoot.appendingPathComponent("\(i) - 2026-10-01.RAF"))
            try Data("j\(i)".utf8).write(to: jpegs.appendingPathComponent("\(i) - 2026-10-01.JPG"))
        }

        let suiteName = "FujiCullTest.v33FilterAdv.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let vm = CullingViewModel(bookmarkStore: BookmarkStore(defaults: defaults))
        vm.autoAdvanceOnFlag = true
        vm.setEditingRoot(editingRoot)
        #expect(vm.pairs.count == 4)

        let ids = vm.pairs.map(\.id)

        // 1. Unreviewed filter + Auto-Advance ON: flagging #1 drops it out -> selects #2 (NOT #3!)
        vm.setFilter(.unreviewed)
        #expect(vm.selectedPairID == ids[0])
        vm.stageFlag(.keepRAW)
        #expect(vm.selectedPairID == ids[1])

        // Flag #2 -> selects #3
        vm.stageFlag(.keepJPEG)
        #expect(vm.selectedPairID == ids[2])

        // 2. Undo (`Cmd+Z`) brings #2 back into Unreviewed filter and focuses #2 WITHOUT resetting activeFilter!
        vm.undoLastFlag()
        #expect(vm.activeFilter == .unreviewed)
        #expect(vm.selectedPairID == ids[1])

        // 3. Auto-Advance OFF + Unreviewed filter: flagging #2 removes it -> selects #3 cleanly
        vm.autoAdvanceOnFlag = false
        vm.stageFlag(.discard)
        #expect(vm.selectedPairID == ids[2])

        // 4. Flag remaining two shots (#3 and #4) -> empty Unreviewed filter sets selectedPairID == nil!
        vm.autoAdvanceOnFlag = true
        vm.stageFlag(.keepRAW)
        #expect(vm.selectedPairID == ids[3])
        vm.stageFlag(.keepRAW)
        #expect(vm.filteredPairs.isEmpty)
        #expect(vm.selectedPairID == nil)

        // 5. All filter + Auto-Advance ON: flagging index 0 stays in list -> advances +1 to index 1
        vm.setFilter(.all)
        #expect(vm.selectedPairID == ids[0])
        vm.stageFlag(.keepBoth)
        #expect(vm.selectedPairID == ids[1])

        // 6. Keep RAW filter: clearing flag on index 0 removes it -> selects the next Keep RAW item cleanly!
        vm.setFilter(.keepRAW)
        let keepRAWIDs = vm.filteredPairs.map(\.id)
        #expect(keepRAWIDs == [ids[2], ids[3]])
        #expect(vm.selectedPairID == ids[2])
        vm.clearCurrentFlag()
        #expect(vm.selectedPairID == ids[3])
    }

    @MainActor
    @Test func v33WorkspaceRefreshResyncsExternalChangesPrunesStaleStateAndPauseIsolatesDecodes() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FujiCullTests-Resync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let editingRoot = root.appendingPathComponent("EDITING", isDirectory: true)
        let shoot = editingRoot.appendingPathComponent("2026-10-01", isDirectory: true)
        let jpegs = editingRoot.appendingPathComponent("jpegs/2026-10-01", isDirectory: true)
        try FileManager.default.createDirectory(at: shoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: jpegs, withIntermediateDirectories: true)

        let raw1 = shoot.appendingPathComponent("1 - 2026-10-01.RAF")
        let jpg1 = jpegs.appendingPathComponent("1 - 2026-10-01.JPG")
        let raw2 = shoot.appendingPathComponent("2 - 2026-10-01.RAF")
        try Data("r1".utf8).write(to: raw1)
        try Data("j1".utf8).write(to: jpg1)
        try Data("r2".utf8).write(to: raw2)

        let suiteName = "FujiCullTest.v33Resync.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let vm = CullingViewModel(bookmarkStore: BookmarkStore(defaults: defaults))
        vm.autoAdvanceOnFlag = false
        vm.setEditingRoot(editingRoot)
        vm.selectSingleFolder(relativePath: "2026-10-01")

        let pair1 = try #require(vm.pairs.first(where: { $0.baseName == "1 - 2026-10-01" }))
        let pair2 = try #require(vm.pairs.first(where: { $0.baseName == "2 - 2026-10-01" }))
        vm.selectPair(id: pair1.id)
        vm.stageFlag(.keepRAW)
        vm.selectPair(id: pair2.id)
        vm.stageFlag(.discard)

        // Simulate external Finder edits: delete pair2's RAW file and add a brand-new pair3!
        try FileManager.default.removeItem(at: raw2)
        try Data("r3".utf8).write(to: shoot.appendingPathComponent("3 - 2026-10-01.RAF"))

        // Trigger Cmd+R full resync
        await vm.refreshWorkspaceAndLibraryAsync()

        #expect(vm.selectedFolderPaths == Set(["2026-10-01"]))
        #expect(vm.pairs.map(\.baseName) == ["1 - 2026-10-01", "3 - 2026-10-01"])
        #expect(vm.decisions[pair1.id] == .keepRAW)
        #expect(vm.decisions[pair2.id] == nil) // pruned stale key for externally deleted photo!

        // Verify .cull_state.json on disk pruned the deleted photo key too
        let stateData = try Data(contentsOf: shoot.appendingPathComponent(".cull_state.json"))
        let stateText = String(decoding: stateData, as: UTF8.self)
        #expect(stateText.contains("1 - 2026-10-01"))
        #expect(!stateText.contains("2 - 2026-10-01"))

        // Verify ImageCachePipeline pause/resume batch-execution isolation
        let pipeline = ImageCachePipeline()
        await pipeline.pauseAllDecodingForBatchExecution()
        var rejectedWhilePaused = false
        do {
            _ = try await pipeline.loadProxyImage(for: jpg1, role: .jpeg, lensCorrectionEnabled: false)
        } catch is CancellationError {
            rejectedWhilePaused = true
        }
        #expect(rejectedWhilePaused)
        await pipeline.resumeDecodingAfterBatchExecution()

        // Verify Importer groups maintain persistent UUIDs across description edits & splits
        let importVM = SDCardImportViewModel(
            editingRoot: editingRoot,
            dayCutoffHour: 4,
            imagePipeline: pipeline,
            onDayCutoffChanged: { _ in }
        )
        let now = Date()
        importVM.allScannedItems = [
            ImportPhotoItem(id: "a", baseName: "DSCF0001", rawURL: raw1, jpegURL: jpg1, captureDate: now, hasEXIFDate: true, totalSizeBytes: 10),
            ImportPhotoItem(id: "b", baseName: "DSCF0002", rawURL: raw1, jpegURL: jpg1, captureDate: now.addingTimeInterval(5), hasEXIFDate: true, totalSizeBytes: 10)
        ]
        importVM.selectedItemIDs = Set(["a", "b"])
        importVM.rebuildDefaultGroupsFromSelection()
        let originalGroupID = try #require(importVM.currentGroups.first?.id)
        importVM.setDescription("My Trip", forGroupID: originalGroupID)
        #expect(importVM.currentGroups.first?.id == originalGroupID)
        #expect(importVM.currentGroups.first?.customDescription == "My Trip")
    }

    // MARK: - V3.4 Tests: Waiter Ref-Counting, Fast EXIF & Burst Probe, Memoized ViewModels, Mode-Aware Decode & UI Fixes

    /// Helper creating a valid JPEG file on disk with optional EXIF capture date/subseconds and high-frequency content.
    private func writeSyntheticJPEG(
        to url: URL,
        width: Int = 640,
        height: Int = 480,
        exifDateTimeOriginal: String? = nil,
        exifSubsecOriginal: String? = nil,
        quality: CGFloat = 0.92,
        noisy: Bool = false
    ) throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        if noisy {
            pixels.withUnsafeMutableBytes { rawBuf in
                let words = rawBuf.bindMemory(to: UInt64.self)
                var state: UInt64 = 0x9E37_79B9_7F4A_7C15
                for i in 0..<words.count {
                    state ^= state << 13
                    state ^= state >> 7
                    state ^= state << 17
                    // Set alpha bytes (bytes 3 and 7) to 0xFF
                    words[i] = state | 0xFF00_0000_FF00_0000
                }
            }
        } else {
            pixels.withUnsafeMutableBytes { rawBuf in
                let u32 = rawBuf.bindMemory(to: UInt32.self)
                for y in 0..<height {
                    let g = UInt32((y * 255) / max(1, height - 1)) << 8
                    let rowStart = y * width
                    for x in 0..<width {
                        let r = UInt32((x * 255) / max(1, width - 1))
                        u32[rowStart + x] = 0xFF00_0000 | g | r
                    }
                }
            }
        }

        let cgImage: CGImage = try pixels.withUnsafeMutableBytes { rawBuf in
            let ctx = try #require(
                CGContext(
                    data: rawBuf.baseAddress,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width * 4,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            )
            return try #require(ctx.makeImage())
        }

        let dest = try #require(
            CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)
        )
        var props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        if let exifDateTimeOriginal {
            var exifDict: [CFString: Any] = [
                kCGImagePropertyExifDateTimeOriginal: exifDateTimeOriginal
            ]
            if let exifSubsecOriginal {
                exifDict[kCGImagePropertyExifSubsecTimeOriginal] = exifSubsecOriginal
            }
            props[kCGImagePropertyExifDictionary] = exifDict
        }
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))
    }

    @Test func v34SharedInFlightDecodeWaiterRefCountingAndDiskCacheFingerprint() async throws {
        try await withTempDirectory { dir in
            let cacheDir = dir.appendingPathComponent("PreviewCache", isDirectory: true)
            let diskCache = PreviewDiskCache(cacheDirectory: cacheDir)
            let pipeline = ImageCachePipeline(diskCache: diskCache)

            // Create a large JPEG so the decode stays in-flight long enough for concurrent waiters to share it.
            let jpegURL = dir.appendingPathComponent("DSCF3401.JPG")
            try writeSyntheticJPEG(to: jpegURL, width: 1600, height: 1200, quality: 0.95, noisy: true)

            // 1. Concurrent proxy waiters: cancelling waiter 1 MUST NOT cancel waiter 2!
            let waiter1 = Task {
                try await pipeline.loadProxyImage(
                    for: jpegURL,
                    role: .jpeg,
                    lensCorrectionEnabled: false,
                    maxPixelSize: 1200,
                    priority: .utility
                )
            }
            let waiter2 = Task {
                try await pipeline.loadProxyImage(
                    for: jpegURL,
                    role: .jpeg,
                    lensCorrectionEnabled: false,
                    maxPixelSize: 1200,
                    priority: .userInitiated
                )
            }

            // Cancel waiter 1 immediately while waiter 2 stays active.
            waiter1.cancel()
            let decoded2 = try await waiter2.value
            #expect(decoded2.image.width > 0)
            #expect(decoded2.image.height > 0)
            #expect(decoded2.nativePixelSize == CGSize(width: 1600, height: 1200))
            _ = try? await waiter1.value

            // Wait briefly for the asynchronous low-priority disk cache write to land on disk,
            // then verify PreviewDiskCache with explicit FileFingerprint matches the computed key.
            try await Task.sleep(nanoseconds: 250_000_000)
            let fp = try #require(FileFingerprint.current(for: jpegURL))
            let keyAuto = diskCache.cacheKey(
                for: jpegURL,
                role: .jpeg,
                lensCorrectionEnabled: false,
                maxPixelSize: 1200
            )
            let keyWithFP = diskCache.cacheKey(
                for: jpegURL,
                role: .jpeg,
                lensCorrectionEnabled: false,
                maxPixelSize: 1200,
                fingerprint: fp
            )
            #expect(keyAuto == keyWithFP)
            let diskHit = diskCache.loadProxy(
                for: jpegURL,
                role: .jpeg,
                lensCorrectionEnabled: false,
                maxPixelSize: 1200,
                fingerprint: fp
            )
            #expect(diskHit != nil)

            // 2. Prefetch cancellation MUST NOT cancel a foreground waiter on the same file!
            let jpegURL2 = dir.appendingPathComponent("DSCF3402.JPG")
            try writeSyntheticJPEG(to: jpegURL2, width: 1600, height: 1200, quality: 0.95, noisy: true)
            let pair0 = PhotoPair(id: "p0", baseName: "DSCF3401", rawURL: nil, jpegURL: jpegURL)
            let pair1 = PhotoPair(id: "p1", baseName: "DSCF3402", rawURL: nil, jpegURL: jpegURL2)

            pipeline.updatePrefetchWindow(
                pairs: [pair0, pair1],
                currentIndex: 0,
                lensCorrectionEnabled: false,
                proxyMaxPixels: 1200,
                direction: 1,
                includeRAW: false,
                includeJPEG: true
            )
            let foregroundTask = Task {
                try await pipeline.loadProxyImage(
                    for: jpegURL2,
                    role: .jpeg,
                    lensCorrectionEnabled: false,
                    maxPixelSize: 1200,
                    priority: .userInitiated
                )
            }
            // Cancel all prefetches immediately by passing an empty prefetch window
            pipeline.updatePrefetchWindow(
                pairs: [],
                currentIndex: 0,
                lensCorrectionEnabled: false,
                proxyMaxPixels: 1200
            )
            let fgDecoded = try await foregroundTask.value
            #expect(fgDecoded.nativePixelSize == CGSize(width: 1600, height: 1200))

            // 3. Concurrent thumbnail waiters: cancelling waiter A must not abort waiter B.
            let thumbA = Task { await pipeline.loadThumbnail(for: jpegURL2, maxPixelSize: 240) }
            let thumbB = Task { await pipeline.loadThumbnail(for: jpegURL2, maxPixelSize: 240) }
            thumbA.cancel()
            let thumbImageB = await thumbB.value
            #expect(thumbImageB != nil)
            _ = await thumbA.value
        }
    }

    @Test func v34ZeroAllocationEXIFDateParserParityAndFastDateProbe() async throws {
        // 1. Parity with DateFormatter across standard timestamps, subseconds, leap years, and invalid strings
        let referenceFormatter = DateFormatter()
        referenceFormatter.locale = Locale(identifier: "en_US_POSIX")
        referenceFormatter.timeZone = TimeZone.current
        referenceFormatter.dateFormat = "yyyy:MM:dd HH:mm:ss"

        let validSamples: [(raw: String, subsec: String?, expectedDisplay: String, expectedFrac: Double)] = [
            ("2026:12:14 17:05:42", nil, "2026-12-14 17:05:42", 0.0),
            ("2026:12:14 17:05:42", "375", "2026-12-14 17:05:42", 0.375),
            ("2026:12:14 17:05:42.25", nil, "2026-12-14 17:05:42", 0.25),
            ("2024:02:29 23:59:59", nil, "2024-02-29 23:59:59", 0.0),
            ("2000:02:29 12:00:00", "5", "2000-02-29 12:00:00", 0.5),
            ("2026:07:04 00:00:00", nil, "2026-07-04 00:00:00", 0.0)
        ]

        for sample in validSamples {
            let (parsedDate, display) = MetadataParser.parseEXIFDate(sample.raw, subsec: sample.subsec)
            let actual = try #require(parsedDate)
            let baseRaw = String(sample.raw.prefix(19))
            let expectedBase = try #require(referenceFormatter.date(from: baseRaw))
            let expected = expectedBase.addingTimeInterval(sample.expectedFrac)
            #expect(abs(actual.timeIntervalSince1970 - expected.timeIntervalSince1970) < 1e-6)
            #expect(display == sample.expectedDisplay)
        }

        let invalidSamples = [
            "",
            "0000:00:00 00:00:00",
            "2026:02:29 12:00:00", // non-leap year
            "1900:02:29 12:00:00", // century non-leap year
            "2026:13:01 00:00:00",
            "2026:04:31 12:00:00",
            "2026:12:14 24:00:00",
            "2026-12-14 17:05:42", // dashes instead of EXIF colons
            "not-a-date"
        ]
        for bad in invalidSamples {
            let (parsedDate, _) = MetadataParser.parseEXIFDate(bad, subsec: nil)
            #expect(parsedDate == nil)
        }

        // 2. Synthetic EXIF JPEG: parseCaptureDateFast matches full parseFile bit-for-bit
        let parser = MetadataParser()
        try await withTempDirectory { dir in
            let jpgURL = dir.appendingPathComponent("exif_date_test.jpg")
            try writeSyntheticJPEG(
                to: jpgURL,
                width: 120,
                height: 80,
                exifDateTimeOriginal: "2026:08:19 14:32:07",
                exifSubsecOriginal: "45"
            )
            let fastDate = try #require(parser.parseCaptureDateFast(at: jpgURL))
            let fullMeta = parser.parseFile(at: jpgURL)
            let fullDate = try #require(fullMeta.captureDate)
            #expect(abs(fastDate.timeIntervalSince1970 - fullDate.timeIntervalSince1970) < 1e-6)
            #expect(fullMeta.captureDateDisplay == "2026-08-19 14:32:07")
        }

        // 3. Real Fujifilm RAF & JPG samples parity (when available locally)
        let realSamples = [
            URL(fileURLWithPath: "/Users/avi/Desktop/photography/Editing/10-12-26/JPEG/DSCF1588.JPG"),
            URL(fileURLWithPath: "/Users/avi/Desktop/photography/Editing/10-12-26/DSCF1588.RAF"),
            URL(fileURLWithPath: "/Users/avi/Desktop/photography/Final/10-12-26/DSCF9908.JPG")
        ]
        for url in realSamples where FileManager.default.fileExists(atPath: url.path) {
            let fastDate = try #require(parser.parseCaptureDateFast(at: url))
            let fullDate = try #require(parser.parseFile(at: url).captureDate)
            #expect(abs(fastDate.timeIntervalSince1970 - fullDate.timeIntervalSince1970) < 1e-6)
        }
    }

    @Test func v34ParsePairSkipsRedundantRAWFallbackAndBurstProbeIsLightweight() async throws {
        let parser = MetadataParser()

        // 1. Always-run synthetic check: parseBurstProbe extracts captureDate & display while skipping
        //    RAW pixel dimensions and file-size stat work.
        try await withTempDirectory { dir in
            let jpgURL = dir.appendingPathComponent("DSCF5001.JPG")
            let rawURL = dir.appendingPathComponent("DSCF5001.RAF")
            try writeSyntheticJPEG(
                to: jpgURL,
                width: 160,
                height: 120,
                exifDateTimeOriginal: "2026:11:03 09:15:22",
                exifSubsecOriginal: "12"
            )
            try Data("dummy-raw-payload".utf8).write(to: rawURL)

            let pair = PhotoPair(id: "dscf5001", baseName: "DSCF5001", rawURL: rawURL, jpegURL: jpgURL)
            let probe = parser.parseBurstProbe(for: pair)
            #expect(probe.captureDate != nil)
            #expect(probe.captureDateDisplay == "2026-11-03 09:15:22")
            #expect(probe.pixelWidth == nil)
            #expect(probe.pixelHeight == nil)
            #expect(probe.rawFileSizeBytes == nil)
            #expect(probe.jpegFileSizeBytes == nil)
        }

        // 2. Real Fujifilm X-S20 check (when local sample library exists):
        //    Pair non-burst DSCF1588.JPG (hasFujifilmMetadata == true, sequenceNumber == nil)
        //    with burst DSCF1641.RAF (sequenceNumber == 1, driveMode == 1).
        //    Because v3.4 removed `|| meta.sequenceNumber == nil`, parsePair MUST NOT redundantly
        //    parse the RAF's MakerNote when the JPEG already has Fujifilm metadata & captureDate!
        let nonBurstJPG = URL(fileURLWithPath: "/Users/avi/Desktop/photography/Editing/10-12-26/JPEG/DSCF1588.JPG")
        let burstRAF = URL(fileURLWithPath: "/Users/avi/Desktop/photography/Editing/10-12-26/DSCF1641.RAF")
        if FileManager.default.fileExists(atPath: nonBurstJPG.path),
           FileManager.default.fileExists(atPath: burstRAF.path) {
            let syntheticPair = PhotoPair(
                id: "nonburst-check",
                baseName: "DSCF1588",
                rawURL: burstRAF,
                jpegURL: nonBurstJPG
            )
            let fullMeta = parser.parsePair(syntheticPair)
            #expect(fullMeta.hasFujifilmMetadata)
            #expect(fullMeta.filmSimulation == "Nostalgic Neg.")
            #expect(fullMeta.sequenceNumber == nil) // Proves burstRAF MakerNote was NOT redundantly parsed!
            #expect(fullMeta.pixelWidth == 6240)
            #expect(fullMeta.pixelHeight == 4160)

            // parseBurstProbe on paired shot skips RAW dimensions, file sizes, and non-burst recipe tags
            let pairedProbe = parser.parseBurstProbe(for: syntheticPair)
            #expect(pairedProbe.captureDate != nil)
            #expect(pairedProbe.pixelWidth == nil)
            #expect(pairedProbe.rawFileSizeBytes == nil)
            #expect(pairedProbe.filmSimulation == nil)

            // parseBurstProbe on RAW-only burst shot extracts captureDate + Fujifilm burst tags
            let rawOnlyBurst = PhotoPair(
                id: "burst-raf",
                baseName: "DSCF1641",
                rawURL: burstRAF,
                jpegURL: nil
            )
            let burstProbe = parser.parseBurstProbe(for: rawOnlyBurst)
            #expect(burstProbe.captureDate != nil)
            #expect(burstProbe.sequenceNumber == 1)
            #expect(burstProbe.driveMode == 1)
            #expect(burstProbe.pixelWidth == nil)
            #expect(burstProbe.rawFileSizeBytes == nil)
        }
    }

    @MainActor
    @Test func v34MemoizedViewModelsCachesResetFiltersCacheGenerationAndPreservedCustomDateRange() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FujiCullTests-v34Memo-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        do {
            let editingRoot = root.appendingPathComponent("EDITING", isDirectory: true)
            let finalRoot = root.appendingPathComponent("FINAL", isDirectory: true)
            let shootA = editingRoot.appendingPathComponent("2026-10-01", isDirectory: true)
            let shootAJPEGs = editingRoot.appendingPathComponent("jpegs/2026-10-01", isDirectory: true)
            let shootB = editingRoot.appendingPathComponent("2026-10-02", isDirectory: true)
            let shootBJPEGs = editingRoot.appendingPathComponent("jpegs/2026-10-02", isDirectory: true)
            let finalShoot = finalRoot.appendingPathComponent("2026-10-01", isDirectory: true)
            let finalMisc = finalShoot.appendingPathComponent("misc", isDirectory: true)

            for dir in [shootA, shootAJPEGs, shootB, shootBJPEGs, finalShoot, finalMisc] {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            }

            let rawA1 = shootA.appendingPathComponent("DSCF0001.RAF")
            let jpgA1 = shootAJPEGs.appendingPathComponent("DSCF0001.JPG")
            let rawA2 = shootA.appendingPathComponent("DSCF0002.RAF")
            let jpgA2 = shootAJPEGs.appendingPathComponent("DSCF0002.JPG")
            let rawB1 = shootB.appendingPathComponent("DSCF0003.RAF")
            let jpgB1 = shootBJPEGs.appendingPathComponent("DSCF0003.JPG")
            let libPhoto1 = finalShoot.appendingPathComponent("IMG_0001.JPG")
            let libPhoto2 = finalShoot.appendingPathComponent("IMG_0002.JPG")
            let libMisc1 = finalMisc.appendingPathComponent("IMG_0003.JPG")

            try await Task.detached(priority: .userInitiated) {
                try Data("ra1".utf8).write(to: rawA1)
                try self.writeSyntheticJPEG(to: jpgA1, width: 120, height: 80)
                try Data("ra2".utf8).write(to: rawA2)
                try self.writeSyntheticJPEG(to: jpgA2, width: 120, height: 80)
                try Data("rb1".utf8).write(to: rawB1)
                try self.writeSyntheticJPEG(to: jpgB1, width: 120, height: 80)
                try self.writeSyntheticJPEG(to: libPhoto1, width: 80, height: 60, exifDateTimeOriginal: "2026:10:01 10:00:00")
                try self.writeSyntheticJPEG(to: libPhoto2, width: 80, height: 60, exifDateTimeOriginal: "2026:10:05 12:00:00")
                try self.writeSyntheticJPEG(to: libMisc1, width: 80, height: 60, exifDateTimeOriginal: "2026:10:10 15:00:00")
            }.value

            // 1. CullingViewModel memoized caches, per-folder counts & cacheGeneration bumps
            let suiteName = "FujiCullTest.v34Memo.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suiteName)!
            defer { defaults.removePersistentDomain(forName: suiteName) }

            let pipeline = ImageCachePipeline(
                diskCache: PreviewDiskCache(cacheDirectory: root.appendingPathComponent("Cache", isDirectory: true))
            )
            let vm = CullingViewModel(bookmarkStore: BookmarkStore(defaults: defaults), imagePipeline: pipeline)
            vm.autoAdvanceOnFlag = false
            vm.setEditingRoot(editingRoot)

            #expect(vm.pairs.count == 3)
            #expect(vm.count(for: FilmstripFilter.all) == 3)
            #expect(vm.count(for: FilmstripFilter.unreviewed) == 3)
            #expect(vm.pendingActionCount == 0)

            let pairA1 = try #require(vm.pairs.first(where: { $0.baseName == "DSCF0001" }))
            let pairA2 = try #require(vm.pairs.first(where: { $0.baseName == "DSCF0002" }))
            let pairB1 = try #require(vm.pairs.first(where: { $0.baseName == "DSCF0003" }))

            vm.selectPair(id: pairA1.id)
            vm.stageFlag(.keepRAW)
            vm.selectPair(id: pairA2.id)
            vm.stageFlag(.keepJPEG)
            vm.selectPair(id: pairB1.id)
            vm.stageFlag(.discard)

            #expect(vm.pendingActionCount == 3)
            #expect(vm.count(for: CullFlag.keepRAW) == 1)
            #expect(vm.count(for: CullFlag.keepJPEG) == 1)
            #expect(vm.count(for: CullFlag.discard) == 1)
            #expect(vm.count(for: FilmstripFilter.unreviewed) == 0)
            #expect(vm.pendingActionCount(inRelativeFolder: "2026-10-01") == 2)
            #expect(vm.pendingActionCount(inRelativeFolder: "2026-10-02") == 1)

            vm.setFilter(.keepRAW)
            #expect(vm.filteredPairs.map(\.id) == [pairA1.id])
            #expect(vm.galleryDisplayItems.map(\.id) == [pairA1.id])
            vm.setFilter(.all)

            // cacheGeneration bumps on clearPreviewDiskCache and when a cached file changes on disk during Cmd+R refresh
            let gen0 = vm.cacheGeneration
            vm.clearPreviewDiskCache()
            #expect(vm.cacheGeneration == gen0 + 1)

            // Warm thumbnail cache for jpgA1, modify jpgA1 on disk, then refresh -> stale entry evicted & cacheGeneration bumped
            _ = await pipeline.loadThumbnail(for: jpgA1, maxPixelSize: 240)
            try await Task.detached(priority: .userInitiated) {
                try self.writeSyntheticJPEG(to: jpgA1, width: 200, height: 140, quality: 0.96, noisy: true)
            }.value
            let genBeforeRefresh = vm.cacheGeneration
            await vm.refreshWorkspaceAndLibraryAsync()
            #expect(vm.cacheGeneration > genBeforeRefresh)

            // 2. FinalLibraryViewModel memoized counts/filters, refresh preserving custom date range & resetFilters()
            let libraryVM = FinalLibraryViewModel(imagePipeline: pipeline)
            libraryVM.refresh(finalRoot: finalRoot)
            for _ in 0..<80 where libraryVM.isScanning {
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            #expect(!libraryVM.isScanning)
            #expect(libraryVM.allItems.count == 3)
            #expect(libraryVM.totalFinalOnlyCount == 2)
            #expect(libraryVM.totalMiscOnlyCount == 1)
            #expect(libraryVM.photoCountByDayKey["2026-10-01"] == 1)
            #expect(libraryVM.photoCountByDayKey["2026-10-05"] == 1)
            #expect(libraryVM.photoCountByDayKey["2026-10-10"] == 1)
            #expect(libraryVM.groupedSections.count == 3)

            // Filter by miscOnly + search
            libraryVM.miscFilter = .miscOnly
            #expect(libraryVM.filteredItems.map(\.baseName) == ["IMG_0003"])
            libraryVM.miscFilter = .all
            libraryVM.searchQuery = "IMG_0002"
            #expect(libraryVM.filteredItems.map(\.baseName) == ["IMG_0002"])
            libraryVM.searchQuery = ""

            // Choose a custom date range covering ONLY Oct 4..6, then refresh the same finalRoot:
            // customStartDate and customEndDate MUST be preserved across refresh!
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone.current
            let userStart = cal.date(from: DateComponents(year: 2026, month: 10, day: 4, hour: 0))!
            let userEnd = cal.date(from: DateComponents(year: 2026, month: 10, day: 6, hour: 23))!
            libraryVM.datePreset = .customRange
            libraryVM.customStartDate = userStart
            libraryVM.customEndDate = userEnd
            #expect(libraryVM.filteredItems.map(\.baseName) == ["IMG_0002"])

            libraryVM.refresh(finalRoot: finalRoot)
            for _ in 0..<80 where libraryVM.isScanning {
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            #expect(abs(libraryVM.customStartDate.timeIntervalSince1970 - userStart.timeIntervalSince1970) < 1.0)
            #expect(abs(libraryVM.customEndDate.timeIntervalSince1970 - userEnd.timeIntervalSince1970) < 1.0)
            #expect(libraryVM.filteredItems.map(\.baseName) == ["IMG_0002"])

            // resetFilters() resets miscFilter, datePreset, searchQuery AND restores custom date span
            libraryVM.miscFilter = .finalOnly
            libraryVM.searchQuery = "0002"
            libraryVM.resetFilters()
            #expect(libraryVM.miscFilter == .all)
            #expect(libraryVM.datePreset == .allTime)
            #expect(libraryVM.searchQuery == "")
            #expect(libraryVM.filteredItems.count == 3)
            #expect(cal.isDate(libraryVM.customStartDate, inSameDayAs: cal.date(from: DateComponents(year: 2026, month: 10, day: 1))!))
            #expect(cal.isDate(libraryVM.customEndDate, inSameDayAs: cal.date(from: DateComponents(year: 2026, month: 10, day: 10))!))

            // 3. SDCardImportViewModel memoized selection totals, scroll buckets & in-place group description edit
            let importVM = SDCardImportViewModel(
                editingRoot: editingRoot,
                dayCutoffHour: 4,
                scrollSpanDays: 1,
                imagePipeline: pipeline,
                onDayCutoffChanged: { _ in }
            )
            let d1 = cal.date(from: DateComponents(year: 2026, month: 10, day: 1, hour: 12))!
            let d2 = cal.date(from: DateComponents(year: 2026, month: 10, day: 3, hour: 14))!
            importVM.allScannedItems = [
                ImportPhotoItem(id: "i1", baseName: "DSCF0001", rawURL: rawA1, jpegURL: jpgA1, captureDate: d1, hasEXIFDate: true, totalSizeBytes: 1_000),
                ImportPhotoItem(id: "i2", baseName: "DSCF0002", rawURL: rawA2, jpegURL: nil, captureDate: d2, hasEXIFDate: true, totalSizeBytes: 2_500)
            ]
            #expect(importVM.availableShootingDays == ["2026-10-01", "2026-10-03"])
            #expect(importVM.scrollBuckets.count == 2)
            #expect(importVM.photoCountByDayKey["2026-10-01"] == 1)
            #expect(importVM.photoCountByDayKey["2026-10-03"] == 1)

            importVM.selectAllVisible()
            #expect(importVM.selectedTotalBytes == 3_500)
            #expect(importVM.selectedTotalFiles == 3) // 1 paired (2 files) + 1 RAW-only (1 file)
            importVM.rebuildDefaultGroupsFromSelection()
            #expect(importVM.currentGroups.count == 2)
            let g0ID = importVM.currentGroups[0].id
            let g1ID = importVM.currentGroups[1].id
            importVM.setDescription("Kyoto", forGroupID: g0ID)
            #expect(importVM.currentGroups[0].id == g0ID)
            #expect(importVM.currentGroups[1].id == g1ID)
            #expect(importVM.currentGroups[0].computedFolderName == "2026-10-01 - Kyoto")
        }
    }

    @MainActor
    @Test func v34ModeAwareDecodingAndJPEGCompressionConvergence() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FujiCullTests-v34Mode-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        do {
            let editingRoot = root.appendingPathComponent("EDITING", isDirectory: true)
            let shoot = editingRoot.appendingPathComponent("2026-10-01", isDirectory: true)
            let jpegs = editingRoot.appendingPathComponent("jpegs/2026-10-01", isDirectory: true)
            try FileManager.default.createDirectory(at: shoot, withIntermediateDirectories: true)
            try FileManager.default.createDirectory(at: jpegs, withIntermediateDirectories: true)

            let rawURL = shoot.appendingPathComponent("DSCF6001.RAF")
            let jpgURL = jpegs.appendingPathComponent("DSCF6001.JPG")
            // Dummy unreadable RAW + valid synthetic JPEG lets us deterministically detect whether RAW decode ran.
            try await Task.detached(priority: .userInitiated) {
                try Data("synthetic-invalid-raf".utf8).write(to: rawURL)
                try self.writeSyntheticJPEG(to: jpgURL, width: 320, height: 240, exifDateTimeOriginal: "2026:10:01 11:22:33")
            }.value

            let suiteName = "FujiCullTest.v34ModeAware.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suiteName)!
            defer { defaults.removePersistentDomain(forName: suiteName) }

            let pipeline = ImageCachePipeline(
                diskCache: PreviewDiskCache(cacheDirectory: root.appendingPathComponent("Cache", isDirectory: true))
            )
            let vm = CullingViewModel(bookmarkStore: BookmarkStore(defaults: defaults), imagePipeline: pipeline)
            vm.viewerMode = .jpegOnly
            vm.setEditingRoot(editingRoot)

            // Wait for Stage 1 JPEG decode to finish in `.jpegOnly` mode
            for _ in 0..<80 where vm.isLoadingJPEG {
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            #expect(vm.currentJPEGDecoded != nil)
            #expect(vm.currentRAWDecoded == nil)
            #expect(!vm.isLoadingRAW)
            #expect(vm.rawLoadError == nil) // Proves RAW decode was completely skipped in .jpegOnly!

            // Switching to `.split` immediately triggers RAW decode
            vm.setViewerMode(.split)
            for _ in 0..<80 where vm.isLoadingRAW {
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            #expect(vm.currentRAWDecoded != nil || vm.rawLoadError != nil) // RAW decode actually ran!

            // Reverse direction: `.rawOnly` skips JPEG decode when RAW is present, then `.split` loads JPEG!
            pipeline.clearMemoryCaches()
            vm.viewerMode = .rawOnly
            vm.loadImagesForCurrentPair()
            for _ in 0..<80 where vm.isLoadingRAW {
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            #expect(vm.currentJPEGDecoded == nil)
            #expect(!vm.isLoadingJPEG)
            #expect(vm.jpegLoadError == nil)

            vm.setViewerMode(.split)
            for _ in 0..<80 where vm.isLoadingJPEG {
                try await Task.sleep(nanoseconds: 25_000_000)
            }
            #expect(vm.currentJPEGDecoded != nil)

            // JPEGCompressionService convergence (starting with 0.82 first-probe & autoreleasepool iterations)
            let largeNoisyJPG = root.appendingPathComponent("large_noisy.JPG")
            let compressedOut = root.appendingPathComponent("compressed_out.JPG")
            try await Task.detached(priority: .userInitiated) {
                try self.writeSyntheticJPEG(
                    to: largeNoisyJPG,
                    width: 800,
                    height: 600,
                    exifDateTimeOriginal: "2026:10:01 18:45:00",
                    quality: 0.99,
                    noisy: true
                )
            }.value
            let compressor = JPEGCompressionService()
            let origBytes = compressor.fileSizeBytes(at: largeNoisyJPG)
            let targetCeiling: Int64 = max(80_000, origBytes / 2)
            #expect(compressor.requiresCompression(at: largeNoisyJPG, maxBytes: targetCeiling))

            let outcome = try await Task.detached(priority: .userInitiated) {
                try compressor.compressPreservingMetadata(
                    from: largeNoisyJPG,
                    to: compressedOut,
                    maxBytes: targetCeiling
                )
            }.value
            #expect(outcome.wasCompressed)
            #expect(outcome.outputBytes > 0)
            #expect(outcome.outputBytes <= targetCeiling)

            // Verify EXIF date survived compression and output decodes cleanly
            let parsedOut = MetadataParser().parseFile(at: compressedOut)
            #expect(parsedOut.captureDateDisplay == "2026-10-01 18:45:00")
            let decodedOut = try RawImageDecoder().decodeJPEG(at: compressedOut, tier: .full)
            #expect(decodedOut.image.width == 800)
            #expect(decodedOut.image.height == 600)
        }
    }

    @Test func v34ReviewExecutePerFolderRawOnlyCountAccuracyWithCoexistingKeepBoth() async throws {
        try await withTempDirectory { root in
            let editingRoot = root.appendingPathComponent("EDITING", isDirectory: true)
            let finalRoot = root.appendingPathComponent("FINAL", isDirectory: true)
            let shoot = editingRoot.appendingPathComponent("2026-10-12", isDirectory: true)
            let jpegs = editingRoot.appendingPathComponent("jpegs/2026-10-12", isDirectory: true)

            for dir in [finalRoot, shoot, jpegs] {
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            }

            for i in 1...4 {
                try Data("raw\(i)".utf8).write(to: shoot.appendingPathComponent("DSCF000\(i).RAF"))
                try Data("jpg\(i)".utf8).write(to: jpegs.appendingPathComponent("DSCF000\(i).JPG"))
            }

            let pairs = try FolderScanner().scan(shootFolder: shoot, editingRoot: editingRoot)
            #expect(pairs.count == 4)

            // Coexisting Keep RAW Only (2), Keep Both (1), and Keep JPEG Final (1)
            let decisionsMixed: [String: CullFlag] = [
                pairs[0].id: .keepRAW,
                pairs[1].id: .keepRAW,
                pairs[2].id: .keepBoth,
                pairs[3].id: .keepJPEG
            ]
            let engine = BatchExecutionEngine()
            let mixedPlan = engine.buildPlan(
                shootFolder: shoot,
                editingRoot: editingRoot,
                finalRoot: finalRoot,
                pairs: pairs,
                decisions: decisionsMixed
            )

            #expect(mixedPlan.rawsStayingCount == 3) // 2 keepRAW + 1 keepBoth
            #expect(mixedPlan.keepBothPairIDs.count == 1)
            #expect(mixedPlan.jpegsMovingToFinalCount == 1)
            let mixedSummary = ReviewExecuteSheet.perFolderCountSummary(mixedPlan)
            #expect(mixedSummary.contains("1 final"))
            #expect(mixedSummary.contains("1 both"))
            #expect(mixedSummary.contains("2 raw"))

            // Keep Both ONLY (0 Keep RAW Only): must show "1 both" and NOT show "raw"!
            let decisionsKeepBothOnly: [String: CullFlag] = [
                pairs[2].id: .keepBoth
            ]
            let keepBothOnlyPlan = engine.buildPlan(
                shootFolder: shoot,
                editingRoot: editingRoot,
                finalRoot: finalRoot,
                pairs: pairs,
                decisions: decisionsKeepBothOnly
            )
            #expect(keepBothOnlyPlan.rawsStayingCount == 1)
            #expect(keepBothOnlyPlan.keepBothPairIDs.count == 1)
            let keepBothSummary = ReviewExecuteSheet.perFolderCountSummary(keepBothOnlyPlan)
            #expect(keepBothSummary == "1 both")
        }
    }
}
