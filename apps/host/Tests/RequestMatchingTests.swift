import Testing

@testable import CadenzaHost

struct RequestMatchingTests {
    private func candidate(_ id: String, title: String = "Song", artist: String = "Artist") -> RequestMatching.Candidate
    {
        RequestMatching.Candidate(id: id, title: title, artist: artist)
    }

    @Test func pairsASongThatAppearsOnceOnEachSideAndIgnoresOtherRows() {
        let pairs = RequestMatching.uniquePairs(
            rows: [candidate("row-1"), candidate("row-2", title: "Other")],
            requests: [candidate("entry-1")])

        #expect(pairs == ["row-1": "entry-1"])
    }

    @Test func leavesIdenticalRowsUnpairedSoThePersonChoosesWhichIsTheRequest() {
        let pairs = RequestMatching.uniquePairs(
            rows: [candidate("row-1"), candidate("row-2")],
            requests: [candidate("entry-1")])

        #expect(pairs.isEmpty)
    }

    @Test func leavesIdenticalRequestsUnpairedWhenTheirRowIsNotUnique() {
        let pairs = RequestMatching.uniquePairs(
            rows: [candidate("row-1")],
            requests: [candidate("entry-1"), candidate("entry-2")])

        #expect(pairs.isEmpty)
    }

    @Test func neverPairsTheSameTitleByAnotherArtist() {
        let pairs = RequestMatching.uniquePairs(
            rows: [candidate("row-1", artist: "Band A")],
            requests: [candidate("entry-1", artist: "Band B")])

        #expect(pairs.isEmpty)
    }
}
