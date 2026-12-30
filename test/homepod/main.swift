import Foundation

let D = UserDefaults.standard
let local = Song(id: "music", name: "Mac", artist: "Local")
let sample = #"{"state":"playing","time":100,"token":"abc","title":"Test","artist":"Singer","album":"Album","position":5.12,"duration":180}"#
func event(_ state: String, _ offset: String = "5.12") -> PodEvent {
    let json = sample.replacingOccurrences(of: "playing", with: state).replacingOccurrences(of: "5.12", with: offset)
    return try! JSONDecoder().decode(PodEvent.self, from: Data(json.utf8))
}
let remote = event("playing")
let active = remote.playback(at: 100.4, current: Song())!
precondition(abs(active.position - 5.52) < 0.001 && active.playing)
precondition(active.song.name == "Test" && active.song.artist == "Singer" && active.song.album == "Album")
precondition(remote.preferred(over: (local, 3, true), current: active.song, now: 101) == nil)
precondition(remote.preferred(over: (local, 3, false), current: local, now: 101)?.song == active.song)
precondition(remote.preferred(over: nil, current: Song(), now: 101)?.song == active.song)
let systemTrack = Song(id: "player|Song|Artist", name: "Song", artist: "Artist")
precondition(remote.preferred(over: (systemTrack, 2, true), current: active.song, now: 101) == nil)
precondition(remote.preferred(over: (systemTrack, 2, false), current: systemTrack, now: 101)?.position == 6.12)
precondition(event("offline").preferred(over: (systemTrack, 2, false), current: active.song, now: 101) == nil)
precondition(event("paused").playback(at: 101, current: local) == nil)
let pause = event("paused").playback(at: 101, current: active.song)!
precondition(!pause.playing && pause.position == 5.12)
precondition(event("playing","99.75").playback(at: 100, current: pause.song)?.position == 99.75)
precondition(event("playing","-2").playback(at: 101, current: local) == nil)
precondition(event("offline").playback(at: 101, current: local) == nil)
precondition(remote.playback(at: 105, current: active.song) == nil)
precondition(remote.playback(at: 90, current: active.song) == nil)
print("PASS source selection, time alignment, pause, seek, restart and stale samples")
