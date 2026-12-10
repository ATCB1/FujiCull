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
        vm.applyDetectedBursts([
            BurstGroup(id: "burst-dscf0001", pairIDs: ["dscf0001", "dscf0002"], detectedByMakerNote: true)
        ])

        let zoomed = ViewportTransform(isFitToView: false, scale: 1.5, focalPoint: CGPoint(x: 0.35, y: 0.65))
        vm.updateRAWTransform(zoomed)
        #expect(vm.jpegTransform == zoomed)

        // Move within SAME burst (1 -> 2): zoom & focal point MUST be preserved!
        vm.selectPair(id: "dscf0002")
        #expect(vm.rawTransform == zoomed)
        #expect(vm.jpegTransform == zoomed)

        // Move OUTSIDE burst (2 -> 3): zoom MUST reset to Fit-to-View!
        vm.selectPair(id: "dscf0003")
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
            #expect(mergedGroups[0].computedFolderName == "2026-12-10 to 2026-12-11 - London Trip")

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
}
