import Foundation

private func assertCheck(_ condition: @autoclosure () -> Bool, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
    if !condition() {
        fputs("FAIL (\(file):\(line)): \(message)\n", stderr)
        exit(1)
    }
}

@main
struct TrackISRCTests {
    static func main() {
        testNormalize()
        testDeezerMatch()
        testMusicBrainzMatch()
        print("TrackISRC unit checks passed")
    }

    private static func testNormalize() {
        assertCheck(TrackISRC.normalize("us-gf1-99-42501") == "USGF19942501", "Hyphenated lowercase ISRC should normalize")
        assertCheck(TrackISRC.normalize("  rub421401310 ") == "RUB421401310", "Trimmed lowercase ISRC should normalize")
        assertCheck(TrackISRC.normalize("123456789012") == nil, "Invalid country prefix should return nil")
        assertCheck(TrackISRC.normalize("USGF199425") == nil, "Short string should return nil")
        assertCheck(TrackISRC.normalize(nil) == nil, "Nil input should return nil")
    }

    private static func testDeezerMatch() {
        let json = """
        {
          "data": [
            {
              "id": 2,
              "title": "Искала (Live)",
              "duration": 237,
              "isrc": "FRX201655282",
              "artist": { "name": "Земфира" }
            },
            {
              "id": 1,
              "title": "ИСКАЛА",
              "duration": 214,
              "isrc": "FR6V82120156",
              "artist": { "name": "Земфира" }
            },
            {
              "id": 3,
              "title": "Искала (Remastered)",
              "duration": 215,
              "isrc": "FR6V82120999",
              "artist": { "name": "Земфира" }
            }
          ]
        }
        """.data(using: .utf8)!
        let studio = TrackISRC.bestDeezerMatch(data: json, title: "Искала", artist: "Земфира", durationSec: 214)
        assertCheck(studio == "FR6V82120156", "Should select studio ISRC matching 214s duration, got \(String(describing: studio))")

        let ranked = TrackISRC.rankedDeezerMatches(data: json, title: "Искала", artist: "Земфира", durationSec: 214)
        assertCheck(ranked == ["FR6V82120156", "FR6V82120999"], "Expected ranked studio/remaster ISRCs without distant live cut, got \(ranked)")

        let wrongArtist = TrackISRC.bestDeezerMatch(data: json, title: "Искала", artist: "Другой Артист", durationSec: 214)
        assertCheck(wrongArtist == nil, "Should reject non-matching artist, got \(String(describing: wrongArtist))")

        let wrongDuration = TrackISRC.bestDeezerMatch(data: json, title: "Искала", artist: "Земфира", durationSec: 120)
        assertCheck(wrongDuration == nil, "Should reject candidate differing by > 15s, got \(String(describing: wrongDuration))")
    }

    private static func testMusicBrainzMatch() {
        let json = """
        {
          "recordings": [
            {
              "title": "Smells Like Teen Spirit (Remastered)",
              "length": 301000,
              "isrcs": ["USGF19942501"],
              "artist-credit": [{ "name": "Nirvana" }]
            },
            {
              "title": "Smells Like Teen Spirit",
              "length": 301000,
              "isrcs": [{"id": "USUM72303634"}, {"id": "USGF19942501"}],
              "artist-credit": [{ "name": "Nirvana" }]
            },
            {
              "title": "Smells Like Teen Spirit (Acoustic Cover)",
              "length": 190000,
              "isrcs": ["XX0000000001"],
              "artist-credit": [{ "name": "Cover Band" }]
            }
          ]
        }
        """.data(using: .utf8)!
        let found = TrackISRC.bestMusicBrainzMatch(data: json, title: "Smells Like Teen Spirit", artist: "Nirvana", durationSec: 301)
        assertCheck(found == "USUM72303634", "Exact title should rank first, got \(String(describing: found))")

        let ranked = TrackISRC.rankedMusicBrainzMatches(data: json, title: "Smells Like Teen Spirit", artist: "Nirvana", durationSec: 301)
        assertCheck(ranked == ["USUM72303634", "USGF19942501"], "Expected deduplicated MusicBrainz object + string ISRCs, got \(ranked)")

        var comps = URLComponents(string: "https://musicbrainz.org/ws/2/recording/")!
        comps.queryItems = [URLQueryItem(name: "query", value: #"recording:"Rock & Roll + More" AND artist:"AC+DC" AND isrc:*"#)]
        let encodedQuery = comps.url?.query ?? ""
        assertCheck(!encodedQuery.contains("+&") && encodedQuery.contains("%26"), "URLComponents should percent-encode & and + in query")
    }
}
