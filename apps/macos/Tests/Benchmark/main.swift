import Foundation

func run() throws {
  let phone = Phone()
  try phone.connect()
  defer { phone.close() }
  guard let offer = try phone.offer() else { throw Failure("Start sharing on Android.") }
  let token = (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "")
  let (link, name) = try phone.pairCable(offer, token: token)
  phone.openWireless(link, name: name, keepUSB: true)
  print("Paired", name, link.readyInfo)
  let control = CopyControl()
  control.update = { p in
    if p.fraction == 1 && p.rate > 0 {
      print("Payload MB/s", p.rate, p.pathSummary); fflush(stdout)
    }
  }
  print(try link.testLinks(control, megabytes: 1024))
}
do { try run() } catch { print(error.localizedDescription); exit(1) }
