import Testing
@testable import Turnbell

@Test func audioSourcesRecognizeOnlyThePlayerOrItsOwnHelpers() {
    #expect(MediaPlayer.audioSource(bundleID: "com.spotify.client") == .spotify)
    #expect(MediaPlayer.audioSource(bundleID: "com.spotify.client.helper") == .spotify)
    #expect(MediaPlayer.audioSource(bundleID: "com.spotify.client.helper.renderer") == .spotify)
    #expect(MediaPlayer.audioSource(bundleID: "com.apple.Music") == .music)
    for id in [nil, "", "com.spotify.clienthelper", "com.spotify.client.helperish", "com.apple.MusicMaker", "com.apple.Safari"] {
        #expect(MediaPlayer.audioSource(bundleID: id) == nil)
    }
}
