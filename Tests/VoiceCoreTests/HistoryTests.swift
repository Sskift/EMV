import Foundation
import VoiceCore

func checkHistory() {
  var timeline = DispatchTimeline()
  for bad in [Double.nan, -.infinity, .infinity, -3] { timeline.record(bad) }
  equal(timeline.note(acousticToFinal: nil), "")
  timeline.record(20, switching: true)
  timeline.record(17)
  timeline.record(61)
  timeline.record(80, switching: true)
  equal(timeline.count, 1)
  equal(timeline.note(acousticToFinal: 250), "  ·  音尾后切窗请求 270 ms，操作派发 311 ms")
  timeline.record(98)
  timeline.record(128)
  timeline.record(91)
  equal(timeline.count, 3)
  equal(timeline.note(acousticToFinal: nil), "  ·  定稿后切窗请求 20 ms，首步派发 61 ms，末步派发 128 ms")
  equal(timeline.note(acousticToFinal: 200), "  ·  音尾后切窗请求 220 ms，首步派发 261 ms，末步派发 328 ms")
  equal(timeline.note(acousticToFinal: .nan), "")
  timeline = DispatchTimeline()
  timeline.record(40)
  equal(timeline.note(acousticToFinal: 260), "  ·  音尾后操作派发 300 ms")
  var h = DispatchHistory()
  func add(
    _ s: Double?, _ delay: Double?, _ wait: Double? = nil,
    live: Bool = false, remote: Bool = false, review: Bool = false, demo: Bool = false
  ) {
    h.record(
      acousticToFinal: s, finalToSend: delay, modelWait: wait,
      live: live, remote: remote, reviewed: review, exercise: demo)
  }
  for x: Double? in [nil, -1, .nan, .infinity] {
    add(x, 1)
    add(1, x)
  }
  for bad: Double in [.nan, .infinity, -1, 201] { add(200, 200, bad, remote: true) }
  yes(h.summaries().isEmpty)
  add(250, 150, 148, remote: true)
  add(310, 190, 180, remote: true)
  add(310, 1)
  add(400, 280, live: true)
  add(400, 281, 62, live: true, remote: true)
  add(200, 1500, 230, remote: true, review: true)
  add(210, 50, demo: true)
  let rows = h.summaries()
  equal(rows.map(\.group), DispatchHistory.Group.allCases)
  equal(rows[1].median, 450)
  equal(rows[1].p95, 500)
  equal(rows[1].wait, 164)
  equal(rows[1].speech, 280)
  equal(rows[1].under500, 1)
  equal(rows[0].median, 311)
  isNil(rows[0].wait)
  for n in 1...100 { add(Double(n), 0) }
  let trimmed = h.summaries()
  equal(trimmed.count, 1)
  equal(trimmed[0].count, 100)
  equal(trimmed[0].median, 50.5)
  equal(trimmed[0].p95, 95)
  h = DispatchHistory()
  yes(h.summaries().isEmpty)
}
