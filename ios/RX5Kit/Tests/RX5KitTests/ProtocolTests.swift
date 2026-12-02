import XCTest
@testable import RX5Kit

final class ProtocolTests: XCTestCase {
    private let taipei = TimeZone(identifier: "Asia/Taipei")!
    private let host = RX5Endpoint(host: "192.168.1.254")

    // MARK: whitelist

    func testWhitelistContainsExactlyTheElevenReadCommands() {
        let expected: [(ReadCommand, String)] = [
            (.heartbeat, "3016"), (.firmwareFingerprint, "8005"), (.firmwareVersion, "3012"), (.workMode, "3037"),
            (.allSettings, "3014"), (.fileList, "3015"), (.freeSpaceBytes, "3017"), (.recordedSeconds, "2016"),
            (.remainingRecordSeconds, "2009"), (.sdCardStatus, "3024"), (.batteryLevel, "3019"),
        ]
        XCTAssertEqual(ReadCommand.allCases.count, 11)
        XCTAssertEqual(Set(ReadCommand.allCases.map(\.rawValue)),
                       ["3016", "8005", "3012", "3037", "3014", "3015", "3017", "2016", "2009", "3024", "3019"])
        for (command, raw) in expected {
            XCTAssertEqual(command.rawValue, raw)
            XCTAssertEqual(ReadCommand(rawValue: raw), command)
        }
    }

    func testCommandsOutsideTheWhitelistCannotBeConstructed() {
        // 3001 / 2001 / 3005 / 3006 / 2019 / 3029 are the commands the plan names as forbidden.
        for forbidden in ["3001", "2001", "3005", "3006", "2019", "3029", "3031", "4001", "", "3016 ", "3016&par=1"] {
            XCTAssertNil(ReadCommand(rawValue: forbidden), forbidden)
        }
    }

    func testCommandURLHasExactlyCustomAndCmd() {
        for command in ReadCommand.allCases {
            let url = host.commandURL(command)
            XCTAssertEqual(url.absoluteString, "http://192.168.1.254/?custom=1&cmd=\(command.rawValue)")
        }
    }

    func testLiveStreamURLIsFixedPort8192() {
        XCTAssertEqual(host.liveStreamURL.absoluteString, "http://192.168.1.254:8192")
    }

    // MARK: file URLs

    func testFileURLAcceptsEveryFPATHFromTheRealList() throws {
        let files = try RecordingFile.parseList(Fixture.data("cmd_3015_22files.xml"), timeZone: taipei)
        XCTAssertEqual(files.count, 22)
        for file in files {
            let url = try host.fileURL(forFPATH: file.fpath)
            XCTAssertEqual(url.absoluteString, "http://192.168.1.254/Novatek/Movie/\(file.name)")
            XCTAssertNil(url.query)
        }
    }

    func testFileURLRejectsDangerousOrUnexpectedPaths() {
        let cases: [(String, FilePathError)] = [
            (#"A:\Novatek\Movie\2026_1116_080736_020A.TS?del=1"#, .forbiddenCharacter("?")),
            (#"A:\Novatek\..\x.TS"#, .parentTraversal),
            (#"A:\Novatek\Movie\..\..\x.TS"#, .parentTraversal),
            (#"A:\Other\x.TS"#, .wrongPrefix),
            (#"B:\Novatek\Movie\x.TS"#, .wrongPrefix),
            (#"\Novatek\Movie\x.TS"#, .wrongPrefix),
            (#"A:\Novatek\Movie\x.MP4"#, .wrongExtension),
            (#"A:\Novatek\Movie\x.TS.exe"#, .wrongExtension),
            (#"A:\Novatek\Movie\x#y.TS"#, .forbiddenCharacter("#")),
            (#"A:\Novatek\Movie\x%2e%2e.TS"#, .forbiddenCharacter("%")),
            (#"A:\Novatek\Movie\x y.TS"#, .forbiddenCharacter(" ")),
            ("A:\\Novatek\\Movie\\x\n.TS", .forbiddenCharacter("\n")),
            ("", .wrongPrefix),
        ]
        for (fpath, expected) in cases {
            XCTAssertThrowsError(try host.fileURL(forFPATH: fpath), fpath) { error in
                XCTAssertEqual(error as? FilePathError, expected, fpath)
            }
        }
    }

    func testFileURLExtensionIsCaseInsensitive() throws {
        XCTAssertEqual(try host.fileURL(forFPATH: #"A:\Novatek\Movie\x.ts"#).path, "/Novatek/Movie/x.ts")
    }

    // MARK: fingerprint

    func testFingerprintCheck() throws {
        let real = try XCTUnwrap(FunctionResponse.parse(Fixture.data("cmd_8005.xml")).string)
        XCTAssertEqual(real, "*LZXA221_935H_V1.05-WZX_456#_MODIFY*May 28 2021, 14:47:57")
        XCTAssertTrue(RX5Fingerprint.matches(real))
        XCTAssertTrue(RX5Fingerprint.matches("*LZXA221_935H_V1.05-WZX_456#_MODIFY*"))
        XCTAssertFalse(RX5Fingerprint.matches("*LZXA221_935H_V1.06-WZX_456#_MODIFY*May 28 2021"))
        XCTAssertFalse(RX5Fingerprint.matches(" *LZXA221_935H_V1.05-WZX_456#_MODIFY*"))
        XCTAssertFalse(RX5Fingerprint.matches(""))
    }

    // MARK: Function XML

    func testFunctionXMLValues() throws {
        let cases: [(String, Int, String?, String?)] = [
            ("cmd_3016", 3016, nil, nil),
            ("cmd_3012", 3012, nil, "DVR52AFHW3_YL_V3.19_TS"),
            ("cmd_3037", 3037, "1", nil),
            ("cmd_3017", 3017, "27362131968", nil),
            ("cmd_2016", 2016, "31", nil),
            ("cmd_2009", 2009, "8545", nil),
            ("cmd_3024", 3024, "33", nil),
            ("cmd_3019", 3019, "5", nil),
        ]
        for (name, cmd, value, string) in cases {
            let response = try FunctionResponse.parse(Fixture.data("\(name).xml"))
            XCTAssertEqual(response, FunctionResponse(cmd: cmd, status: 0, value: value, string: string), name)
        }
        XCTAssertEqual(try FunctionResponse.parse(Fixture.data("cmd_3017.xml")).intValue, 27_362_131_968)
    }

    func testFunctionXMLRejectsBrokenInput() {
        XCTAssertThrowsError(try FunctionResponse.parse(Data("<html><body>hi</body></html>".utf8))) { error in
            XCTAssertEqual(error as? RX5Error, .parse("unexpected root element <html>"))
        }
        XCTAssertThrowsError(try FunctionResponse.parse(Data("<Function><Cmd>3016</Cmd></Function>".utf8))) { error in
            XCTAssertEqual(error as? RX5Error, .parse("missing <Cmd> or <Status>"))
        }
        XCTAssertThrowsError(try FunctionResponse.parse(Data("<Function><Cmd>3016".utf8)))
        XCTAssertThrowsError(try FunctionResponse.parse(Data("<Function><Cmd>x</Cmd><Status>0</Status></Function>".utf8)))
    }

    func testFunctionParserRefusesA3014Document() throws {
        XCTAssertThrowsError(try FunctionResponse.parse(Fixture.data("cmd_3014.xml"))) { error in
            XCTAssertEqual(error as? RX5Error, .parse("repeated <Cmd>"))
        }
    }

    // MARK: 3014

    func testSettingsHas22PairsWithRealValues() throws {
        let settings = try SettingsXML.parse(Fixture.data("cmd_3014.xml"))
        XCTAssertEqual(settings.count, 22)
        XCTAssertEqual(settings["2003"], "1") // loop recording
        XCTAssertEqual(settings["2011"], "0") // G-sensor
        XCTAssertEqual(settings["3028"], "2") // PiP layout
        XCTAssertEqual(settings["2020"], "50")
        XCTAssertEqual(settings["2022"], "8000")
        XCTAssertEqual(settings["3008"], "7")
        XCTAssertEqual(settings["1002"], "0")
        XCTAssertEqual(settings["2016"], "1")
        XCTAssertEqual(settings["2007"], "1")
        XCTAssertEqual(Set(settings.keys), [
            "1002", "2016", "2001", "2002", "2003", "2004", "2005", "2020", "2021", "2022", "2023", "2024",
            "2006", "2007", "2008", "2011", "2012", "3007", "3008", "3009", "3028", "3033",
        ])
    }

    func testSettingsRejectsUnpairedAndDuplicateEntries() {
        XCTAssertThrowsError(try SettingsXML.parse(Data("<Function><Cmd>1</Cmd><Cmd>2</Cmd><Status>0</Status></Function>".utf8))) { error in
            XCTAssertEqual(error as? RX5Error, .parse("<Cmd> 1 has no <Status>"))
        }
        XCTAssertThrowsError(try SettingsXML.parse(Data("<Function><Cmd>1</Cmd><Status>0</Status><Cmd>1</Cmd><Status>1</Status></Function>".utf8))) { error in
            XCTAssertEqual(error as? RX5Error, .parse("duplicate setting 1"))
        }
        XCTAssertThrowsError(try SettingsXML.parse(Data("<Function><Cmd>1</Cmd></Function>".utf8)))
    }

    // MARK: 3015

    func testFileListHas22FilesWithRealNamesSizesLensesAndDates() throws {
        let files = try RecordingFile.parseList(Fixture.data("cmd_3015_22files.xml"), timeZone: taipei)
        XCTAssertEqual(files.count, 22)
        XCTAssertEqual(files.map(\.sequence), Array(1...22))

        let first = files[0]
        XCTAssertEqual(first.name, "2021_0101_000011_001B.TS")
        XCTAssertEqual(first.fpath, #"A:\Novatek\Movie\2021_0101_000011_001B.TS"#)
        XCTAssertEqual(first.size, 279_483_244)
        XCTAssertEqual(first.lens, .rear)
        XCTAssertEqual(first.attr, 32)
        XCTAssertFalse(first.isLocked)
        XCTAssertEqual(first.timestampKey, "2021_0101_000011")
        XCTAssertEqual(first.startDate, date(2021, 1, 1, 0, 0, 11))
        XCTAssertEqual(first.time, date(2021, 1, 1, 0, 3, 10))

        let rear019 = files[18]
        XCTAssertEqual(rear019.name, "2026_1116_080736_019B.TS")
        XCTAssertEqual(rear019.size, 96_564_508)
        XCTAssertEqual(rear019.lens, .rear)
        XCTAssertEqual(rear019.startDate, date(2026, 11, 16, 8, 7, 36))
        XCTAssertEqual(rear019.time, date(2026, 11, 16, 8, 8, 34))

        let front020 = files[19]
        XCTAssertEqual(front020.name, "2026_1116_080736_020A.TS")
        XCTAssertEqual(front020.size, 96_504_160)
        XCTAssertEqual(front020.lens, .front)
        XCTAssertEqual(front020.sequence, 20)

        let last = files[21]
        XCTAssertEqual(last.name, "2026_1116_080856_022A.TS")
        XCTAssertEqual(last.size, 267_386_880)
        XCTAssertEqual(last.lens, .front)
        XCTAssertEqual(last.time, date(2026, 11, 16, 8, 11, 46))

        // The clock was reset in the past: file name says 2021 but TIME says 2026 (PROTOCOL.md 0).
        let clockJump = files[4]
        XCTAssertEqual(clockJump.name, "2021_0101_015645_005B.TS")
        XCTAssertEqual(clockJump.startDate, date(2021, 1, 1, 1, 56, 45))
        XCTAssertEqual(clockJump.time, date(2026, 11, 15, 19, 39, 48))
    }

    func testAttr33IsReportedAsLocked() throws {
        let xml = try String(contentsOf: Fixture.url("cmd_3015_22files.xml"))
            .replacingOccurrences(of: "<ATTR>32</ATTR>", with: "<ATTR>33</ATTR>")
        let files = try RecordingFile.parseList(Data(xml.utf8), timeZone: taipei)
        XCTAssertTrue(files.allSatisfy(\.isLocked))
        XCTAssertTrue(RecordingGroup.group(files).allSatisfy(\.isLocked))
    }

    func testFileListRejectsMalformedEntries() {
        func list(name: String = "2026_1116_080736_020A.TS", size: String = "1", time: String = "2026/11/16 08:08:34") -> Data {
            Data("""
            <LIST><ALLFile><File><NAME>\(name)</NAME><FPATH>A:\\Novatek\\Movie\\\(name)</FPATH><SIZE>\(size)</SIZE>\
            <TIMECODE>1</TIMECODE><TIME>\(time)</TIME><ATTR>32</ATTR></File></ALLFile></LIST>
            """.utf8)
        }
        XCTAssertNoThrow(try RecordingFile.parseList(list(), timeZone: taipei))
        XCTAssertThrowsError(try RecordingFile.parseList(list(name: "photo.JPG"), timeZone: taipei)) { error in
            XCTAssertEqual(error as? RX5Error, .parse("unrecognised file name photo.JPG"))
        }
        XCTAssertThrowsError(try RecordingFile.parseList(list(name: "2026_1116_080736_020C.TS"), timeZone: taipei))
        XCTAssertThrowsError(try RecordingFile.parseList(list(size: "big"), timeZone: taipei)) { error in
            XCTAssertEqual(error as? RX5Error, .parse("non-numeric SIZE in 2026_1116_080736_020A.TS"))
        }
        XCTAssertThrowsError(try RecordingFile.parseList(list(time: "2026/13/45 08:08:34"), timeZone: taipei)) { error in
            XCTAssertEqual(error as? RX5Error, .parse("unparseable TIME in 2026_1116_080736_020A.TS"))
        }
        XCTAssertThrowsError(try RecordingFile.parseList(Data("<LIST><ALLFile><File><NAME>x</NAME></File></ALLFile></LIST>".utf8), timeZone: taipei))
    }

    func testRecordingGroupsPairFrontAndRearAndMarkNewestAsRecording() throws {
        let files = try RecordingFile.parseList(Fixture.data("cmd_3015_22files.xml"), timeZone: taipei)
        let groups = RecordingGroup.group(files)
        XCTAssertEqual(groups.count, 11)
        XCTAssertEqual(groups.map(\.sequence), [2, 4, 6, 8, 10, 12, 14, 16, 18, 20, 22])

        for group in groups {
            XCTAssertEqual(group.front?.timestampKey, group.timestampKey)
            XCTAssertEqual(group.rear?.timestampKey, group.timestampKey)
        }
        let first = groups[0]
        XCTAssertEqual(first.timestampKey, "2021_0101_000011")
        XCTAssertEqual(first.rear?.name, "2021_0101_000011_001B.TS")
        XCTAssertEqual(first.front?.name, "2021_0101_000011_002A.TS")

        let previous = groups[9]
        XCTAssertEqual(previous.front?.name, "2026_1116_080736_020A.TS")
        XCTAssertEqual(previous.rear?.name, "2026_1116_080736_019B.TS")
        XCTAssertFalse(previous.isRecording)
        XCTAssertTrue(previous.isDownloadable)

        let newest = groups[10]
        XCTAssertEqual(newest.rear?.sequence, 21)
        XCTAssertEqual(newest.front?.sequence, 22)
        XCTAssertEqual(newest.startDate, date(2026, 11, 16, 8, 8, 56))
        XCTAssertTrue(newest.isRecording)
        XCTAssertFalse(newest.isDownloadable)
        XCTAssertEqual(groups.filter(\.isRecording).count, 1)
    }

    func testGroupWithOnlyOneLensStillGroups() throws {
        let files = try RecordingFile.parseList(Fixture.data("cmd_3015_22files.xml"), timeZone: taipei)
        let groups = RecordingGroup.group(files.filter { $0.name != "2026_1116_080736_019B.TS" })
        XCTAssertEqual(groups.count, 11)
        XCTAssertNil(groups[9].rear)
        XCTAssertEqual(groups[9].front?.sequence, 20)
    }

    private func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int, _ s: Int) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = taipei
        return cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: s))!
    }
}
