import Foundation

// Pure parsing and request construction, also compiled by the offline regression tests.
private struct FormQuestion {
    let title: String
    let entryID: String
    let options: [String]
    let page: Int?
    let targets: [String: Int]
}

struct GoogleFormDefinition {
    let responseURL: String
    let formTitle: String
    let branchEntry: String?
    let returnBranchEntry: String?
    let requiredEntries: [Int: Set<String>]
    let quantityLabel: String
    let hasReturnBranch: Bool
    let numberingHistory: String
    let returnHistory: String
    let branchNumberingValue: String
    let branchReturnValue: String
    let waybillEntry: String?
    let driverIDEntry: String?
    let driverIsName: Bool
    let quantityEntry: String?
    let mobileEntry: String?
    let mobileOptions: [String]

    let returnIDEntry: String?
    let returnIsName: Bool
    let returnMobileEntry: String?
    let returnMobileOptions: [String]
}

enum NumberingError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let value): value
        }
    }
}

extension GoogleFormDefinition {
    static func parse(viewURL: String, html: String) throws -> GoogleFormDefinition {
        let pattern = #"FB_PUBLIC_LOAD_DATA_\s*=\s*(.*?);\s*</script>"#
        let regex = try NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators])
        let range = NSRange(html.startIndex..<html.endIndex, in: html)
        guard let match = regex.firstMatch(in: html, range: range),
              let jsonRange = Range(match.range(at: 1), in: html)
        else {
            throw NumberingError.message("Google Form 구조를 읽지 못했습니다.")
        }

        let jsonText = String(html[jsonRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = jsonText.data(using: .utf8) else {
            throw NumberingError.message("Google Form 데이터를 읽지 못했습니다.")
        }
        let root = try JSONSerialization.jsonObject(with: data)
        var questions: [FormQuestion] = []
        var sectionPages: [Int: Int] = [:]
        var required: [Int: Set<String>] = [:]
        var gridNumber: (id: String, choice: String)?
        var gridReturn: (id: String, choice: String)?
        var lastPage = 0
        // Google Forms page breaks (type 8) determine pageHistory. The return
        // section can precede the numbering section, even with identical titles.
        if let rootArray = root as? [Any], rootArray.count > 1,
           let form = rootArray[1] as? [Any], form.count > 1, let items = form[1] as? [Any] {
            var page = 0
            for case let item as [Any] in items where item.count > 3 {
                if (item[3] as? Int) == 8 {
                    page += 1
                    lastPage = page
                    if let section = item[0] as? Int { sectionPages[section] = page }
                    continue
                }
                if item.count > 4, let answers = item[4] as? [[Any]] {
                    for answer in answers where answer.count > 2 {
                        guard let id = (answer[0] as? NSNumber)?.stringValue else { continue }
                        if (answer[2] as? Int) == 1 { required[page, default: []].insert(id) }
                        // A single-column grid encodes the operation as the row's
                        // entry ID and posts the column name as its value.
                        if (item[3] as? Int) == 7, answer.count > 3,
                           let rows = answer[3] as? [String], let label = rows.first,
                           let columns = answer[1] as? [[Any]], columns.count == 1,
                           let column = columns.first?.first as? String {
                            if label.contains("채번") { gridNumber = (id, column) }
                            else if label.contains("반품") { gridReturn = (id, column) }
                        }
                    }
                }
                collectQuestions(item, page: page, into: &questions)
            }
        }
        if questions.isEmpty { collectQuestions(root, page: nil, into: &questions) }

        func key(_ value: String) -> String {
            value.uppercased().replacingOccurrences(of: #"\s+"#, with: "", options: .regularExpression)
        }

        func isNumberingChoice(_ text: String) -> Bool { key(text).contains("채번") }
        func isReturnChoice(_ text: String) -> Bool { key(text).contains("반품") && !isNumberingChoice(text) }
        // Some required selectors have only a numbering choice.
        let selectors = questions.filter {
            $0.options.contains(where: isNumberingChoice) &&
                ($0.options.contains(where: isReturnChoice) || key($0.title).contains("요청"))
        }
        // Start at the selector shown on the first page. Another copy can
        // exist in a skipped section, with a different entry ID.
        let branch = selectors.first
        let numberChoice = branch?.options.first(where: isNumberingChoice)
        let returnChoice = branch?.options.first(where: isReturnChoice)
        let branchNumberingValue = numberChoice ?? gridNumber?.choice ?? "채번 요청"
        let branchReturnValue = returnChoice ?? gridReturn?.choice ?? "반품 송장 출력"

        // Do not match the branch selector as an ID, waybill or camp.
        let selectorIDs = Set(selectors.map { $0.entryID })
        questions.removeAll { selectorIDs.contains($0.entryID) }
        func targetPage(_ value: String) throws -> Int? {
            guard let section = branch?.targets[value], section > 0 else { return nil }
            guard let page = sectionPages[section] else {
                throw NumberingError.message("캠프 양식에서 연결된 페이지를 찾을 수 없습니다.")
            }
            return page
        }
        let numberTarget = try targetPage(branchNumberingValue)
        let returnTarget = try targetPage(branchReturnValue)
        func onPath(_ question: FormQuestion, _ target: Int?) -> Bool {
            target == nil || question.page == target || question.page == 0
        }
        let numberingFields = questions.filter { onPath($0, numberTarget) }
        // Map questions by their actual role and ordering, not by camp-specific IDs.
        let waybill = numberingFields.first {
            let k = key($0.title)
            return k.contains("송장") && (!k.contains("반품") || k.contains("채번")) &&
                !k.contains("[반품출력]") && !k.contains("아이디") &&
                !k.contains("반송장출력") && !k.contains("송장출력요청하시는")
        }
        let quantityQuestion = numberingFields.first {
            let k = key($0.title)
            return (k.contains("채번") || k.contains("총박스수량")) &&
                (k.contains("수량") || k.contains("갯수") || k.contains("개수"))
        }
        let billPosition = waybill.flatMap { b in questions.firstIndex { $0.entryID == b.entryID } }
        let qtyPosition = quantityQuestion.flatMap { q in questions.firstIndex { $0.entryID == q.entryID } }
        func isIdentity(_ q: FormQuestion) -> Bool {
            let k = key(q.title)
            return k.contains("아이디") || k.contains("기사ID") || k.contains("기사님ID") ||
                k.contains("기사님계정") || k.contains("[채번]기사님이름") ||
                k.contains("[반품출력]기사님이름") || k.contains("성함입력")
        }
        func identityScore(_ position: Int, _ q: FormQuestion) -> Int {
            let k = key(q.title)
            var score = k.contains("[채번]") ? 1200 : 0
            if k.contains("기사님아이디") { score += 100 }
            if let bill = billPosition {
                score -= abs(position - bill) * 30
                if position > bill {
                    score += 250
                    if let qty = qtyPosition, position < qty { score += 800 }
                }
            }
            return score
        }
        let identities = questions.enumerated().filter { isIdentity($0.element) }
        let numberPage = numberTarget ?? waybill?.page ?? quantityQuestion?.page
        let scopedIDs = identities.filter {
            !key($0.element.title).contains("[반품출력]") &&
                (numberPage == nil || $0.element.page == numberPage || $0.element.page == 0)
        }
        let localIDs = scopedIDs.filter { $0.element.page == numberPage }
        let driverQuestion = (localIDs.isEmpty ? scopedIDs : localIDs).max {
            identityScore($0.offset, $0.element) < identityScore($1.offset, $1.element)
        }?.element
        func usesName(_ q: FormQuestion) -> Bool {
            let title = key(q.title)
            return title.contains("기사님이름") || title.contains("성함")
        }
        let driverIsName = driverQuestion.map(usesName) ?? false
        let otherIDs = identities.map { $0.element }.filter {
            onPath($0, returnTarget) && $0.entryID != driverQuestion?.entryID && !key($0.title).contains("[채번]")
        }
        let taggedReturn = otherIDs.first { key($0.title).contains("[반품출력]") }
        let separateReturn = otherIDs.last { $0.page != numberPage && $0.page != 0 }
        let branched = returnChoice != nil || gridReturn != nil
        let singlePage = branched && lastPage == 0 && questions.allSatisfy { $0.page == 0 }
        let canShareID = (singlePage || returnTarget != nil) && identities.count == 1 && driverQuestion?.page == 0
        let sharedID = canShareID && !key(driverQuestion?.title ?? "").contains("[채번]") ? driverQuestion : nil
        let returnID = taggedReturn ?? separateReturn ?? otherIDs.last ?? sharedID
        let returnPage = returnTarget ?? returnID?.page
        let mobiles = questions.enumerated().filter {
            let k = key($0.element.title)
            return (k.contains("캠프") || k.contains("SITE") || k.contains("모바일선택")) && !isIdentity($0.element) && !$0.element.options.isEmpty
        }
        func mobileScore(_ position: Int, _ q: FormQuestion) -> Int {
            let k = key(q.title)
            var score = k.contains("요청") ? 70 : 0
            if let qty = qtyPosition {
                if position > qty { score += 700 }
                score -= abs(position - qty) * 10
            }
            if let bill = billPosition, position > bill { score += 200 }
            return score
        }
        let numberingMobile = mobiles.filter {
            let k = key($0.element.title)
            return !k.contains("반품") && (numberPage == nil || $0.element.page == numberPage || $0.element.page == 0)
        }.max { mobileScore($0.offset, $0.element) < mobileScore($1.offset, $1.element) }?.element
        let returnMobiles = mobiles.filter {
            onPath($0.element, returnPage)
        }
        let taggedMobile = returnMobiles.first {
            let k = key($0.element.title)
            return k.contains("반품") || k.contains("[반품출력]")
        }?.element
        let separateMobile = returnMobiles.last { $0.element.entryID != numberingMobile?.entryID }?.element
        let sharedMobile = returnMobiles.first { $0.element.page == 0 && returnPage != 0 }?.element
        let sharedSingleMobile = singlePage && mobiles.count == 1 ? numberingMobile : nil
        let returnMobile = taggedMobile ?? separateMobile ?? sharedMobile ?? sharedSingleMobile
        func history(_ page: Int?, fallback: Int) -> String {
            // Forms without a selector traverse the full sequence, even if
            // the second section only contains optional return fields.
            if branch == nil && !branched && lastPage > 0 {
                return (0...lastPage).map { String($0) }.joined(separator: ",")
            }
            let target = page ?? (branched ? fallback : 0)
            if target == 0 { return "0" }
            if branched || numberTarget != nil {
                let start = branch?.page ?? 0
                let steps = Array(0...start) + (target > start ? [target] : [])
                return steps.map { String($0) }.joined(separator: ",")
            }
            return (0...target).map { String($0) }.joined(separator: ",")
        }
        return GoogleFormDefinition(
            responseURL: formResponseURL(viewURL),
            formTitle: title(in: html),
            branchEntry: branch?.entryID ?? gridNumber?.id,
            returnBranchEntry: branch?.entryID ?? gridReturn?.id,
            requiredEntries: required,
            quantityLabel: key(quantityQuestion?.title ?? "").contains("총박스수량") ? "총 박스 수량" : "채번 수량",
            hasReturnBranch: branched && branch?.targets[branchReturnValue] != -2,
            numberingHistory: history(numberPage, fallback: 1),
            returnHistory: history(returnPage, fallback: 2),
            branchNumberingValue: branchNumberingValue,
            branchReturnValue: branchReturnValue,
            waybillEntry: waybill?.entryID,
            driverIDEntry: driverQuestion?.entryID,
            driverIsName: driverIsName,
            quantityEntry: quantityQuestion?.entryID,
            mobileEntry: numberingMobile?.entryID,
            mobileOptions: numberingMobile?.options ?? [],
            returnIDEntry: returnID?.entryID,
            returnIsName: returnID.map(usesName) ?? false,
            returnMobileEntry: returnMobile?.entryID,
            returnMobileOptions: returnMobile?.options ?? []
        )
    }

    private static func title(in html: String) -> String {
        guard let start = html.range(of: "<title>", options: .caseInsensitive),
              let end = html.range(of: "</title>", options: .caseInsensitive, range: start.upperBound..<html.endIndex) else { return "" }
        return String(html[start.upperBound..<end.lowerBound])
    }

    func matchesCamp(_ camp: String) -> Bool {
        let title = formTitle.replacingOccurrences(of: " ", with: "")
        guard let token = title.range(of: #"[가-힣]+[0-9]+캠프"#, options: .regularExpression) else { return true }
        let namedCamp = String(title[token].dropLast(2))
        let requested = camp.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "_", with: "")
        return namedCamp.hasSuffix(requested) || requested.hasSuffix(namedCamp)
    }

    var returnUnavailableReason: String? {
        if returnMobileOptions.count == 1 && returnMobileOptions[0].contains("현장") {
            return "이 캠프의 반품 송장 출력은 현장에서 요청하세요."
        }
        if returnIDEntry == nil || (branchEntry != nil && !hasReturnBranch) {
            return "이 양식에는 반품 송장 출력에 필요한 기사 정보 입력란이 없습니다. 캠프에 요청 방법을 확인하세요."
        }
        return nil
    }

    private static func collectQuestions(_ value: Any, page: Int?, into output: inout [FormQuestion]) {
        if let array = value as? [Any] {
            if array.count > 4,
               let title = array[1] as? String,
               let answers = array[4] as? [Any],
               let answer = answers.first as? [Any],
               let rawID = answer.first {
                let entryID: String?
                if let number = rawID as? NSNumber {
                    entryID = number.stringValue
                } else {
                    entryID = rawID as? String
                }

                if let entryID, !entryID.isEmpty, !title.isEmpty, entryID.allSatisfy(\.isNumber) {
                    var options: [String] = []
                    var targets: [String: Int] = [:]
                    if answer.count > 1, let optionRows = answer[1] as? [Any] {
                        for row in optionRows {
                            if let row = row as? [Any], let option = row.first as? String, !option.isEmpty {
                                options.append(option)
                                if row.count > 2, let section = row[2] as? Int { targets[option] = section }
                            }
                        }
                    }
                    output.append(FormQuestion(title: title, entryID: entryID, options: options, page: page, targets: targets))
                }
            }
            array.forEach { collectQuestions($0, page: page, into: &output) }
        } else if let dictionary = value as? [String: Any] {
            dictionary.values.forEach { collectQuestions($0, page: page, into: &output) }
        }
    }

    private static func formResponseURL(_ value: String) -> String {
        var result = value
        if let question = result.firstIndex(of: "?") { result = String(result[..<question]) }
        if let hash = result.firstIndex(of: "#") { result = String(result[..<hash]) }
        if result.hasSuffix("/viewform") {
            return String(result.dropLast("/viewform".count)) + "/formResponse"
        }
        return result
    }

    func request(returnLabel: Bool, driver: String, mobile: String, waybill: String, quantity: String) throws -> URLRequest {
        guard let url = URL(string: responseURL), url.scheme == "https",
              url.host == "docs.google.com", url.path.hasSuffix("/formResponse") else {
            throw NumberingError.message("채번 양식 주소를 확인하세요.")
        }
        var fields = ["fvv": "1", "pageHistory": returnLabel ? returnHistory : numberingHistory]
        func add(_ id: String?, _ value: String, _ label: String) throws {
            guard let id, !id.isEmpty, fields["entry.\(id)"] == nil,
                  !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw NumberingError.message("\(label) 항목을 확인할 수 없습니다. 캠프 양식을 확인하세요.")
            }
            fields["entry.\(id)"] = value
        }
        if returnLabel, let reason = returnUnavailableReason { throw NumberingError.message(reason) }
        if let selectorID = returnLabel ? returnBranchEntry : branchEntry {
            try add(selectorID, returnLabel ? branchReturnValue : branchNumberingValue, "요청 작업")
        }
        try add(returnLabel ? returnIDEntry : driverIDEntry, driver, "기사 정보")
        if !returnLabel {
            guard waybill.range(of: #"^[0-9]{8,18}$"#, options: .regularExpression) != nil,
                  let count = Int(quantity), count > 0 else {
                throw NumberingError.message("운송장번호와 채번 수량을 확인하세요.")
            }
            try add(waybillEntry, waybill, "운송장번호")
            try add(quantityEntry, String(count), "채번 수량")
        }
        if let mobileID = returnLabel ? returnMobileEntry : mobileEntry {
            let options = returnLabel ? returnMobileOptions : mobileOptions
            guard options.contains(mobile) else {
                throw NumberingError.message("요청 모바일 캠프를 다시 선택하세요.")
            }
            try add(mobileID, mobile, "모바일 캠프")
        }

        for part in (fields["pageHistory"] ?? "").split(separator: ",") {
            guard let page = Int(part), let ids = requiredEntries[page] else { continue }
            guard ids.allSatisfy({ fields["entry.\($0)"] != nil }) else {
                throw NumberingError.message("캠프 양식에 추가 필수 항목이 있습니다. 양식을 직접 열어 확인하세요.")
            }
        }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        func encode(_ s: String) throws -> String {
            guard let encoded = s.addingPercentEncoding(withAllowedCharacters: allowed) else {
                throw NumberingError.message("입력 내용을 확인하세요.")
            }
            return encoded
        }
        let body = try fields.sorted { $0.key < $1.key }.map { pair in
            try encode(pair.key) + "=" + encode(pair.value)
        }.joined(separator: "&")
        var result = URLRequest(url: url, timeoutInterval: 15)
        result.httpMethod = "POST"
        result.httpBody = Data(body.utf8)
        result.setValue("application/x-www-form-urlencoded; charset=UTF-8", forHTTPHeaderField: "Content-Type")
        result.setValue("ko-KR,ko;q=0.9,en;q=0.8", forHTTPHeaderField: "Accept-Language")
        result.setValue("Mozilla/5.0 MaroowellIOS", forHTTPHeaderField: "User-Agent")
        return result
    }
}

enum NumberingReceipt: Equatable {
    case accepted, rejected, unknown

    static func classify(status: Int, html: String) -> Self {
        if status == 400 || status == 403 || status == 404 || status == 410 { return .rejected }
        guard (200..<300).contains(status), !html.isEmpty else { return .unknown }
        // Ignore embedded strings in form definitions and translated script resources.
        let body = html.replacingOccurrences(of: #"(?is)<script\b[^>]*>.*?</script\s*>"#, with: "", options: .regularExpression)
        if body.range(of: #"(?i)<form\b[^>]*action\s*=\s*["'][^"']*/formResponse"#, options: .regularExpression) != nil {
            return .rejected
        }
        if body.contains("usp=form_confirm") || body.contains("freebirdFormviewerViewResponseConfirmationMessage")
            || body.range(of: #"\bclass=["'][^"']*\bvHW8K\b"#, options: .regularExpression) != nil
            || body.contains("응답이 기록되었습니다") || body.localizedCaseInsensitiveContains("Your response has been recorded") {
            return .accepted
        }
        return .unknown
    }

    // One POST only. A timeout can happen after Google has already saved the response.
    static func send(_ request: URLRequest) async throws -> Self {
        let (data, response) = try await NumberingTransport.data(for: request)
        guard let http = response as? HTTPURLResponse, http.url?.host == "docs.google.com" else { return .unknown }
        return classify(status: http.statusCode, html: String(decoding: data, as: UTF8.self))
    }
}

enum NumberingTransport {
    static func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForResource = 22
        config.waitsForConnectivity = false
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        return try await session.data(for: request)
    }
}
