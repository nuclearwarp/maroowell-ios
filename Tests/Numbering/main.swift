import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// Standalone, offline regression tests. Compile with the numbering policy and
// form implementation. No real form, driver data or URLSession is used.
private let viewURL = "https://docs.google.com/forms/d/e/TEST_ONLY/viewform"
private let bill = "123456789012"
private let driver = "test_driver"
private let camp = "산격MB"
private let numberChoice = "채번 요청"
private let returnChoice = "반품 송장 출력 요청"

private func require(_ ok: Bool, _ message: String) {
    if !ok { fatalError(message) }
}

private func expectFailure(_ message: String, _ operation: () throws -> Void) {
    do { try operation() } catch { return }
    fatalError(message)
}

private typealias Item = [Any]

private func question(_ id: Int, _ title: String, _ choices: [String] = [], required: Bool = true) -> Item {
    let options: Any
    if choices.isEmpty { options = NSNull() } else { options = choices.map { [$0] } }
    let answer: [Any] = [id, options, required ? 1 : 0]
    return [1000 + id, title, NSNull(), choices.isEmpty ? 0 : 3, [answer]]
}

private func routedSelector(_ id: Int) -> Item {
    let options: [Item] = [[numberChoice, NSNull(), 901], [returnChoice, NSNull(), 902]]
    let answer: Item = [id, options, 1]
    return [1000 + id, "요청 작업 선택", NSNull(), 3, [answer]]
}

private func page(_ id: Int, _ title: String) -> Item {
    [id, title, NSNull(), 8, NSNull()]
}

private func parse(_ items: [Item]) throws -> GoogleFormDefinition {
    let section: [Any] = [NSNull(), items]
    let root: [Any] = [NSNull(), section]
    let data = try JSONSerialization.data(withJSONObject: root)
    let html = "<script>var FB_PUBLIC_LOAD_DATA_ = \(String(decoding: data, as: UTF8.self));</script>"
    return try GoogleFormDefinition.parse(viewURL: viewURL, html: html)
}

private let selector = question(101, "요청 작업 선택", [numberChoice, returnChoice])
private let numberingFields: [Item] = [
    question(201, "1. 운송장번호 입력"),
    question(202, "2. 아이디 입력"),
    question(203, "3. 채번 수량"),
    question(204, "4. 요청 모바일 캠프", ["본캠프", camp])
]
private let returnFields: [Item] = [
    question(301, "1. 아이디 입력"),
    question(302, "2. 요청 모바일 캠프", ["본캠프", camp])
]
private let first = [page(901, numberChoice)] + numberingFields
private let second = [page(902, returnChoice)] + returnFields

private func build(_ form: GoogleFormDefinition, _ isReturn: Bool,
                   id: String = driver, mobile: String = camp, quantity: String = "2") throws -> URLRequest {
    try form.request(returnLabel: isReturn, driver: id, mobile: mobile,
                     waybill: isReturn ? "" : bill, quantity: isReturn ? "" : quantity)
}

private func fields(_ request: URLRequest) -> [String: String] {
    require(request.httpMethod == "POST", "Expected form POST")
    require(request.url?.absoluteString == "https://docs.google.com/forms/d/e/TEST_ONLY/formResponse",
            "Expected matching form endpoint")
    guard let body = request.httpBody else { fatalError("Expected HTTP body") }
    var parts = URLComponents()
    parts.percentEncodedQuery = String(decoding: body, as: UTF8.self).replacingOccurrences(of: "+", with: "%20")
    var result: [String: String] = [:]
    for pair in parts.queryItems ?? [] {
        require(result[pair.name] == nil, "Duplicate form field \(pair.name)")
        result[pair.name] = pair.value ?? ""
    }
    return result
}

private func verify(_ request: URLRequest, pageHistory: String, isReturn: Bool, branched: Bool) {
    let body = fields(request)
    require(body["pageHistory"] == pageHistory, "Incorrect page history, expected \(pageHistory)")
    var expected: [String: String] = isReturn
        ? ["entry.301": driver, "entry.302": camp]
        : ["entry.201": bill, "entry.202": driver, "entry.203": "2", "entry.204": camp]
    if branched { expected["entry.101"] = isReturn ? returnChoice : numberChoice }
    let entries = body.filter { $0.key.hasPrefix("entry.") }
    require(entries == expected, "Incorrect or cross-branch entries: \(entries)")
}

for reversed in [false, true] {
    let items = [selector] + (reversed ? second + first : first + second)
    let form = try parse(items)
    verify(try build(form, false), pageHistory: reversed ? "0,2" : "0,1", isReturn: false, branched: true)
    verify(try build(form, true), pageHistory: reversed ? "0,1" : "0,2", isReturn: true, branched: true)
    for isReturn in [false, true] {
        expectFailure("Unknown mobile camp accepted") { _ = try build(form, isReturn, mobile: "없는MB") }
        expectFailure("Blank driver accepted") { _ = try build(form, isReturn, id: "  ") }
        let special = "a+b&c=d"
        let body = fields(try build(form, isReturn, id: special))
        require(body[isReturn ? "entry.301" : "entry.202"] == special && body["c"] == nil,
                "Driver ID did not round-trip as a single form field")
    }
    expectFailure("Zero quantity accepted") { _ = try build(form, false, quantity: "0") }
}
// The first selector skips a duplicate selector on page 1. A later unrelated
// page intentionally repeats the driver and mobile titles and choices.
private let daeguIntro: [Item] = [routedSelector(101), page(900, "요청 작업 선택"), routedSelector(102)]
private let unrelated: [Item] = [
    page(903, "기타 요청"),
    question(401, "1. 아이디 입력", required: false),
    question(402, "2. 요청 모바일 캠프", ["본캠프", camp], required: false)
]
private let daegu = try parse(daeguIntro + first + second + unrelated)
verify(try build(daegu, false), pageHistory: "0,2", isReturn: false, branched: true)
verify(try build(daegu, true), pageHistory: "0,3", isReturn: true, branched: true)

private let plain = try parse(numberingFields)
verify(try build(plain, false), pageHistory: "0", isReturn: false, branched: false)
expectFailure("Numbering-only form accepted a return") { _ = try build(plain, true) }
private let singleChoice = try parse([question(101, "요청 작업 선택", [numberChoice])] + numberingFields)
verify(try build(singleChoice, false), pageHistory: "0", isReturn: false, branched: true)
expectFailure("Return accepted in a single-choice numbering form") { _ = try build(singleChoice, true) }
expectFailure("Missing numbering driver field accepted") {
    var items = numberingFields
    items.remove(at: 1)
    _ = try build(parse(items), false)
}
expectFailure("Missing return driver field borrowed from numbering") {
    let items = [selector] + first + [page(902, returnChoice), returnFields[1]]
    _ = try build(parse(items), true)
}
expectFailure("Missing numbering driver field borrowed from return") {
    var missing = first
    missing.remove(at: 2) // page break, waybill, driver, quantity, mobile camp
    let items = [selector] + missing + second
    _ = try build(parse(items), false)
}

private let receipts: [(Int, String, NumberingReceipt)] = [
    (200, "<html><body><div>응답이 기록되었습니다.</div></body></html>", .accepted),
    (200, "<html><body><div>Your response has been recorded.</div></body></html>", .accepted),
    (200, #"<form action="/formResponse" method="post"><input name="entry.301"></form>"#, .rejected),
    (200, #"<script>var message = "응답이 기록되었습니다."; var link = "?usp=form_confirm";</script>"#, .unknown),
    (200, #"<script>var message = "Your response has been recorded.";</script><form action="/forms/d/e/TEST_ONLY/formResponse"><input name="entry.301"></form>"#, .rejected),
    (200, "<html><body>Sign in to continue to Google Forms</body></html>", .unknown),
    (200, "", .unknown),
    (400, "Bad Request", .rejected),
    (503, "Service Unavailable", .unknown)
]
for (status, html, expected) in receipts {
    require(NumberingReceipt.classify(status: status, html: html) == expected,
            "Unexpected receipt for \(status): \(html)")
}

for count in [9, 10, 12, 18, 19] {
    let digits = String(repeating: "1", count: count)
    require(NumberingClipboardPolicy.extract(digits) == ((10...18).contains(count) ? digits : ""),
            "Waybill length check failed at \(count)")
}
require(NumberingClipboardPolicy.extract("주문번호 998877665544\n운송장 번호 : \(bill)") == bill,
        "Order number mistaken for waybill")
require(NumberingClipboardPolicy.extract("운송장번호: \(bill)\n송장 번호：998877665544").isEmpty,
        "Ambiguous labeled waybills accepted")
require(NumberingClipboardPolicy.manual("12345678") == "12345678", "Eight-digit manual waybill rejected")
for count in [7, 9, 10, 18, 19] {
    let digits = String(repeating: "2", count: count)
    require(NumberingClipboardPolicy.manual(digits) == ((8...18).contains(count) ? digits : ""),
            "Manual waybill length check failed at \(count)")
}
require(NumberingClipboardPolicy.manual("주문번호: 998877665544").isEmpty,
        "Order-only text accepted as a manual waybill")
print("Numbering and return label offline regression checks passed.")
