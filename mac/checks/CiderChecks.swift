import Foundation
@main enum CiderChecks {
 static func main() throws {
  let track=Data(#"{"info":{"name":"Fixture track","artistName":"Fixture artist"}}"#.utf8)
  for playing in [true,false] {
   let state=try CiderNowPlaying.parse(track:track,playback:Data("{\"is_playing\":\(playing)}".utf8))
   guard state["title"] as? String == "Fixture track",state["artist"] as? String == "Fixture artist",state["playing"] as? Bool == playing else {fatalError("Lost metadata or playback state")}
  }
  for invalid in [Data(#"{"is_playing":"false"}"#.utf8),Data("{}".utf8),Data("not json".utf8)] {
   do {_ = try CiderNowPlaying.parse(track:track,playback:invalid);fatalError("Accepted invalid state")}catch{}
  }
  do {_ = try CiderNowPlaying.parse(track:Data(repeating:32,count:262145),playback:Data("{}".utf8));fatalError("Accepted oversized response")}catch{}
  print("PASS: Cider metadata, paused/playing states, malformed and oversized responses (no network or Keychain)")
 }
}
