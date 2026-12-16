import SwiftUI
import Foundation
import UIKit
import OSLog

struct NumberingView: View {
    let session: AppSession

    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("maroowell.local.numbering.auto_waybill_clipboard") private var clipboardAutofillEnabled = true
    @State private var waybillUserEdited = false
    @State private var clipboardHint = "복사한 텍스트 전체가 표시됩니다. 제출할 때 운송장번호만 확인합니다."
    @State private var mode: NumberingMode = .menu
    @State private var contexts: [NumberingContext] = []
    @State private var loadedContextDate: String?
    @State private var forms: [String: GoogleFormDefinition] = [:]
    @State private var history: [NumberingHistoryRow] = []
    @State private var selectedContext = 0
    @State private var driverID = ""
    @State private var waybill = ""
    @State private var quantity = ""
    @State private var mobileCamp = ""
    @State private var selectedMonth = ""
    @State private var isLoading = false
    @State private var activeAlert: NumberingAlertState?
    @State private var submission: Submission = .editing
    @State private var formErrors: [String: String] = [:]
    private static let log = Logger(subsystem: "com.maroowell.app", category: "Numbering")

    private let client = SupabaseService.shared.client

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if isLoading {
                    ProgressView()
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }

                if submission.isEditing {
                    switch mode {
                    case .menu:
                        menu.disabled(isLoading)
                    case .numbering:
                        requestForm(returnLabel: false)
                    case .returnLabel:
                        requestForm(returnLabel: true)
                    case .history:
                        historyView
                    }
                } else {
                    submissionPanel
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
        .id(submission.isEditing)
        .navigationBarBackButtonHidden(submission.isBusy)
        .background(MaroowellTheme.background)
        .navigationTitle("채번")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if submission.isEditing && (contexts.isEmpty || loadedContextDate != koreaToday()) {
                await loadContexts()
            }
        }
        .onChange(of: mode) { _, newMode in
            if newMode == .numbering { fillWaybillFromClipboard() }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active, submission.isEditing, !isLoading {
                if loadedContextDate != koreaToday() {
                    mode = .menu
                    forms = [:]
                    contexts = []
                    Task { await loadContexts() }
                } else if mode == .numbering {
                    fillWaybillFromClipboard()
                }
            }
        }
        .onChange(of: clipboardAutofillEnabled) { _, enabled in
            if enabled && mode == .numbering { fillWaybillFromClipboard() }
        }
        .alert(item: $activeAlert) { alert in
            switch alert {
            case .error(let message):
                return Alert(
                    title: Text("오류"),
                    message: Text(message),
                    dismissButton: .cancel(Text("확인"))
                )
            }
        }
    }

    // Render confirmation and progress here instead of presenting a second
    // system alert while the first alert is still dismissing.
    @ViewBuilder
    private var submissionPanel: some View {
        let title = mode == .returnLabel ? "반품 송장 출력 요청" : "채번 요청"
        VStack(alignment: .leading, spacing: 18) {
            Text(title).font(.title3.bold())
            switch submission {
            case .editing:
                EmptyView()
            case .confirm(let prepared):
                Text(prepared.summary).lineSpacing(6)
                HStack(spacing: 12) {
                    Button("취소") {
                        guard case .confirm = submission else { return }
                        submission = .editing
                    }
                        .buttonStyle(.bordered)
                    Button("제출") { beginSubmission() }
                        .buttonStyle(.borderedProminent)
                }
                .controlSize(.large)
            case .sending:
                ProgressView("캠프에 접수 중입니다…")
                    .frame(maxWidth: .infinity)
            case .saving:
                ProgressView("캠프 접수 완료 · 앱 이력 저장 중입니다…")
                    .frame(maxWidth: .infinity)
            case .result(let outcome):
                Text(outcome.title).font(.headline)
                Text(outcome.message).font(.subheadline)
                if outcome == .rejected { directFormLink }
                Button(outcome == .rejected ? "입력 내용 확인" : "목록으로") {
                    if outcome != .rejected { mode = .menu }
                    submission = .editing
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 16))
    }

    @ViewBuilder
    private var directFormLink: some View {
        if let ctx = currentContext, let url = URL(string: normalizeFormURL(ctx.formKey)),
           url.scheme == "https", url.host == "docs.google.com" || url.host == "forms.gle" {
            Link("캠프 양식 직접 열기", destination: url)
        }
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("오늘 정규 스케줄과 용차 배차를 함께 조회하여 채번 정보를 자동 입력합니다.")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(MaroowellTheme.muted)
                .padding(.horizontal, 3)
                .padding(.bottom, 2)

            menuCard(
                asset: "numbering_request",
                title: "채번 요청",
                subtitle: "운송장번호 · 기사 ID · 수량 · 모바일캠프 입력"
            ) {
                Task { await openRequest(returnLabel: false) }
            }

            menuCard(
                asset: "return_label",
                title: "반품 송장 출력 요청",
                subtitle: "기사 ID와 요청 모바일캠프 자동 선택"
            ) {
                Task { await openRequest(returnLabel: true) }
            }

            menuCard(
                asset: "numbering_history",
                title: "채번 데이터 확인",
                subtitle: "정산월별 나의 채번 요청 이력"
            ) {
                Task { await loadHistory() }
            }

            Toggle(isOn: $clipboardAutofillEnabled) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("운송장번호 자동 붙여넣기")
                        .font(.subheadline.weight(.bold))
                    Text("채번 요청에서 복사한 원문 자동 입력 · 이 기기에 설정 저장")
                        .font(.caption)
                        .foregroundStyle(MaroowellTheme.muted)
                }
            }
            .tint(Color(red: 0.145, green: 0.388, blue: 0.922))
            .padding(14)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private func menuCard(
        asset: String,
        title: String,
        subtitle: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(asset)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 56, height: 56)

                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.headline.weight(.black))
                        .foregroundStyle(MaroowellTheme.ink)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(MaroowellTheme.muted)
                        .multilineTextAlignment(.leading)
                }

                Spacer(minLength: 0)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(MaroowellTheme.border, lineWidth: 1)
            }
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func requestForm(returnLabel: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader(returnLabel ? "반품 송장 출력 요청" : "채번 요청")

            fieldCard("오늘 입차 라우트") {
                Picker("오늘 입차 라우트", selection: Binding(
                    get: { selectedContext },
                    set: { index in
                        selectedContext = index
                        syncSelectedContext(returnLabel: returnLabel)
                    }
                )) {
                    ForEach(Array(contexts.enumerated()), id: \.offset) { index, item in
                        Text("\(item.camp) · \(item.route) · \(waveName(item.wave))")
                            .tag(index)
                    }
                }
                .pickerStyle(.menu)
            }

            if let ctx = currentContext, let form = forms[ctx.formKey] {
                if !form.matchesCamp(ctx.camp) {
                    Text("입차 캠프와 연결된 양식의 캠프가 다릅니다. 관리자에게 채번 링크 수정을 요청하세요.")
                        .foregroundStyle(.red)
                } else if returnLabel, let reason = form.returnUnavailableReason {
                    Text(reason).foregroundStyle(MaroowellTheme.ink)
                } else {
                    requestFields(returnLabel: returnLabel, useName: returnLabel ? form.returnIsName : form.driverIsName,
                                  quantityLabel: form.quantityLabel)
                    directFormLink.font(.footnote)
                }
            } else {
                Text(currentContext.flatMap { formErrors[$0.formKey] } ?? "캠프 양식 정보를 불러올 수 없습니다.")
                    .foregroundStyle(.red)
                directFormLink
                Button("다시 불러오기") {
                    Task { await openRequest(returnLabel: returnLabel, index: selectedContext) }
                }
                .disabled(isLoading)
            }
        }
        .disabled(isLoading)
    }

    @ViewBuilder
    private func requestFields(returnLabel: Bool, useName: Bool, quantityLabel: String) -> some View {
        Group {
            fieldCard(useName ? "기사님 이름" : "기사님 아이디") {
                TextField(useName ? "기사 이름" : "기사 ID", text: $driverID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

            if !returnLabel {
                fieldCard("운송장 / 주문번호 복사 내용") {
                    TextEditor(text: Binding(
                        get: { waybill },
                        set: { value in
                            waybillUserEdited = true
                            waybill = String(value.prefix(3000))
                        }
                    ))
                    .frame(minHeight: 85)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityLabel("운송장 / 주문번호 복사 내용")
                }
                Text(clipboardHint)
                    .font(.caption)
                    .foregroundStyle(MaroowellTheme.muted)
                    .padding(.horizontal, 3)

                fieldCard(quantityLabel) {
                    TextField("수량", text: $quantity)
                        .keyboardType(.numberPad)
                }
            }

            fieldCard("요청 모바일 캠프") {
                Picker("요청 모바일 캠프", selection: $mobileCamp) {
                    ForEach(currentMobileOptions(returnLabel: returnLabel), id: \.self) { value in
                        Text(value.isEmpty ? "캠프를 선택하세요" : value).tag(value)
                    }
                }
                .pickerStyle(.menu)
            }

            if let ctx = currentContext {
                Text(autoContextText(ctx))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.blue)
                    .padding(.horizontal, 3)
            }

            Button {
                prepareSubmission(returnLabel: returnLabel)
            } label: {
                Text("요청 내용 확인")
                    .font(.headline.weight(.black))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 50)
                    .background(Color(red: 0.145, green: 0.388, blue: 0.922), in: RoundedRectangle(cornerRadius: 14))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isLoading)
            .padding(.top, 4)
        }
    }

    private var historyView: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionHeader("채번 데이터 확인")

            fieldCard("정산월") {
                Picker("정산월", selection: $selectedMonth) {
                    ForEach(historyMonths, id: \.self) { month in
                        Text(month).tag(month)
                    }
                }
                .pickerStyle(.menu)
            }

            let rows = filteredHistory
            if rows.isEmpty {
                Text("해당 정산월의 채번 데이터가 없습니다.")
                    .foregroundStyle(MaroowellTheme.muted)
                    .padding(.vertical, 18)
            } else {
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(row.isReturnLabel ? "반품 송장 출력 요청" : "채번 요청")
                            .font(.subheadline.weight(.black))
                            .foregroundStyle(MaroowellTheme.ink)
                        Text("\(row.camp) · \(row.mobileCamp)")
                        Text("\(row.driverName) · \(row.coupangID)")
                        if !row.isReturnLabel {
                            Text("운송장 \(row.waybillNo ?? "") · \(row.quantity ?? 0)장")
                        }
                        Text(shortTime(row.requestedAt))
                            .foregroundStyle(MaroowellTheme.muted)
                    }
                    .font(.caption)
                    .padding(13)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 14))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(MaroowellTheme.border, lineWidth: 1)
                    }
                }
            }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 21, weight: .black))
                .foregroundStyle(MaroowellTheme.ink)
            Spacer()
            Button("목록") {
                mode = .menu
            }
            .font(.subheadline.weight(.bold))
        }
    }

    private func fieldCard<Content: View>(
        _ title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.caption.weight(.bold))
                .foregroundStyle(Color(red: 0.2, green: 0.25, blue: 0.33))
            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .stroke(MaroowellTheme.border, lineWidth: 1)
        }
    }

    private var currentContext: NumberingContext? {
        guard contexts.indices.contains(selectedContext) else { return nil }
        return contexts[selectedContext]
    }

    private var historyMonths: [String] {
        let values = Array(Set(history.compactMap { $0.settlementMonth?.isEmpty == false ? $0.settlementMonth : nil }))
            .sorted(by: >)
        return values.isEmpty ? [settlementMonth()] : values
    }

    private var filteredHistory: [NumberingHistoryRow] {
        history.filter {
            !$0.isReturnLabel && ($0.settlementMonth ?? "") == selectedMonth
        }
    }

    private func openRequest(returnLabel: Bool, index: Int = 0) async {
        guard !isLoading, submission.isEditing else { return }
        if loadedContextDate != koreaToday() {
            mode = .menu
            contexts = []
            forms = [:]
            await loadContexts()
            guard loadedContextDate == koreaToday() else { return }
        }
        guard !contexts.isEmpty else {
            activeAlert = .error("오늘 등록된 입차 스케줄이 없습니다.")
            return
        }

        isLoading = true
        defer { isLoading = false }

        var loaded: [String: GoogleFormDefinition] = [:]
        var failures: [String: String] = [:]
        for ctx in contexts {
            let key = ctx.formKey
            guard loaded[key] == nil, failures[key] == nil else { continue }
            do {
                guard !key.isEmpty else { throw NumberingError.message("캠프의 채번 URL이 없습니다.") }
                loaded[key] = try await loadGoogleForm(key)
            } catch {
                Self.log.error("Could not load a numbering form")
                failures[key] = error.localizedDescription
            }
        }
        forms = loaded
        formErrors = failures
        waybill = ""
        quantity = ""
        waybillUserEdited = false
        clipboardHint = "복사한 텍스트 전체가 표시됩니다. 제출할 때 운송장번호만 확인합니다."
        mode = returnLabel ? .returnLabel : .numbering
        selectedContext = contexts.indices.contains(index) ? index : 0
        syncSelectedContext(returnLabel: returnLabel)
    }

    private func loadContexts() async {
        guard !isLoading else { return }
        let today = koreaToday()
        isLoading = true
        defer { isLoading = false }

        do {
            let response = try await client
                .rpc("mw_my_numbering_context_v2", params: ["p_date": today])
                .execute()
            let rows = try JSONDecoder().decode([NumberingContext].self, from: response.data)
            contexts = rows.filter { !$0.route.isEmpty && $0.route != "휴무자" }
            loadedContextDate = today
        } catch {
            loadedContextDate = nil
            activeAlert = .error("오늘 정규·용차 배차 조회 실패: \(error.localizedDescription)")
        }
    }

    private func loadHistory() async {
        guard mode == .menu, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        do {
            let response = try await client
                .from("numbering_requests")
                .select("id,request_type,settlement_month,requested_at,camp,mobile_camp,driver_name,coupang_id,waybill_no,quantity")
                .eq("request_type", value: "numbering")
                .order("requested_at", ascending: false)
                .limit(500)
                .execute()
            history = try JSONDecoder().decode([NumberingHistoryRow].self, from: response.data)
            selectedMonth = historyMonths.first ?? settlementMonth()
            mode = .history
        } catch {
            activeAlert = .error("채번 이력 조회 실패: \(error.localizedDescription)")
        }
    }

    private func syncSelectedContext(returnLabel: Bool) {
        driverID = ""
        mobileCamp = ""
        guard let ctx = currentContext, let form = forms[ctx.formKey] else { return }
        driverID = ((returnLabel && form.returnIsName) || (!returnLabel && form.driverIsName)) ? ctx.driverName : ctx.coupangID
        let options = returnLabel ? form.returnMobileOptions : form.mobileOptions
        let hasMobile = returnLabel ? form.returnMobileEntry != nil : form.mobileEntry != nil
        if !hasMobile {
            mobileCamp = ctx.deliveryLocation.isEmpty ? "본캠프" : ctx.deliveryLocation
            return
        }
        if let match = fuzzyMatch(ctx.deliveryLocation, options: options) {
            mobileCamp = options[match]
        } else {
            // Avoid submitting an unrelated mobile camp without a verified route match.
            mobileCamp = ""
        }
    }

    private func currentMobileOptions(returnLabel: Bool) -> [String] {
        guard let ctx = currentContext, let form = forms[ctx.formKey] else { return [] }
        let options = returnLabel ? form.returnMobileOptions : form.mobileOptions
        let hasMobile = returnLabel ? form.returnMobileEntry != nil : form.mobileEntry != nil
        if !hasMobile { return [mobileCamp.isEmpty ? "본캠프" : mobileCamp] }
        return mobileCamp.isEmpty ? [""] + options : options
    }

    private func autoContextText(_ ctx: NumberingContext) -> String {
        var value = "캠프 \(ctx.camp) · 라우트 \(ctx.route)"
        if !ctx.deliveryLocation.isEmpty {
            value += " · 입차지 \(ctx.deliveryLocation)"
        }
        return value
    }

    private func prepareSubmission(returnLabel: Bool) {
        guard !isLoading, submission.isEditing else { return }
        guard let ctx = currentContext, let form = forms[ctx.formKey] else {
            activeAlert = .error("채번 양식이 없습니다. 목록에서 다시 불러오세요.")
            return
        }
        guard form.matchesCamp(ctx.camp) else {
            activeAlert = .error("입차 캠프와 양식이 일치하지 않습니다.")
            return
        }
        let driver = driverID.trimmingCharacters(in: .whitespacesAndNewlines)
        let useName = returnLabel ? form.returnIsName : form.driverIsName
        let driverLabel = useName ? "기사 이름" : "기사 ID"
        let bill = returnLabel ? "" : NumberingClipboardPolicy.manual(waybill)
        let amount = quantity.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !driver.isEmpty else {
            activeAlert = .error("\(driverLabel) 항목을 입력하세요.")
            return
        }
        guard !mobileCamp.isEmpty else {
            activeAlert = .error("요청 모바일 캠프를 선택하세요.")
            return
        }
        guard returnLabel || !bill.isEmpty else {
            activeAlert = .error("운송장번호 한 개를 입력하세요. 주문번호와 함께 붙여넣을 때는 운송장번호 표시가 필요합니다.")
            return
        }
        do {
            let request = try form.request(returnLabel: returnLabel, driver: driver, mobile: mobileCamp,
                                           waybill: bill, quantity: amount)
            let payload = NumberingInsertRow(
                maroowellInfoID: ctx.infoID,
                driverName: ctx.driverName,
                coupangID: useName ? ctx.coupangID : driver,
                requestType: returnLabel ? "return_label" : "numbering",
                waybillNo: returnLabel ? nil : bill,
                quantity: returnLabel ? nil : Int(amount),
                camp: ctx.camp,
                mobileCamp: mobileCamp
            )
            var lines = ["\(ctx.camp) · \(ctx.route) · \(waveName(ctx.wave))", "\(driverLabel)  \(driver)", "요청 캠프  \(mobileCamp)"]
            if let count = payload.quantity { lines += ["운송장  \(bill)", "\(form.quantityLabel)  \(count)"] }
            submission = .confirm(PreparedSubmission(request: request, payload: payload, summary: lines.joined(separator: "\n")))
        } catch {
            Self.log.error("Numbering request validation failed before POST")
            activeAlert = .error(error.localizedDescription)
        }
    }

    private func beginSubmission() {
        guard case .confirm(let prepared) = submission else { return }
        guard loadedContextDate == koreaToday() else {
            submission = .editing
            mode = .menu
            activeAlert = .error("날짜가 바뀌었습니다. 오늘 배차로 다시 요청하세요.")
            return
        }
        // Lock synchronously, before starting the task. A second tap cannot issue another POST.
        submission = .sending
        Task { await submit(prepared) }
    }

    private func submit(_ prepared: PreparedSubmission) async {
        Self.log.info("Sending numbering form")
        let receipt: NumberingReceipt
        do {
            receipt = try await NumberingReceipt.send(prepared.request)
        } catch {
            Self.log.error("Form transport error, receipt unknown")
            submission = .result(.unknown)
            return
        }
        switch receipt {
        case .rejected:
            Self.log.error("Form rejected or incomplete")
            submission = .result(.rejected)
            return
        case .unknown:
            Self.log.error("Unrecognized form response")
            submission = .result(.unknown)
            return
        case .accepted:
            Self.log.info("Form accepted, saving history")
        }

        // The camp has already accepted this request. Never repeat the POST
        // when the independent Supabase operation fails or runs slowly.
        let token = UUID()
        submission = .saving(token)
        let timeout = Task {
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            guard !Task.isCancelled, case .saving(let current) = submission, current == token else { return }
            Self.log.error("History confirmation timed out after form acceptance")
            submission = .result(.historyUnconfirmed)
        }
        defer { timeout.cancel() }
        do {
            let insertResponse = try await client
                .from("numbering_requests")
                .insert(prepared.payload)
                .select("id")
                .single()
                .execute()
            guard !insertResponse.data.isEmpty else {
                throw NumberingError.message("요청 이력 저장 결과를 확인하지 못했습니다.")
            }
            guard case .saving(let current) = submission, current == token else { return }
            Self.log.info("History saved")
            submission = .result(.saved)
        } catch {
            guard case .saving(let current) = submission, current == token else { return }
            Self.log.error("History save error after form acceptance")
            submission = .result(.historyUnconfirmed)
        }
    }

    private func loadGoogleForm(_ rawURL: String) async throws -> GoogleFormDefinition {
        let normalized = normalizeFormURL(rawURL)
        guard let url = URL(string: normalized), url.scheme == "https" else {
            throw NumberingError.message("채번 URL이 올바르지 않습니다.")
        }

        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("Mozilla/5.0 MaroowellIOS", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 20

        let (data, response) = try await NumberingTransport.data(for: request)
        if (response as? HTTPURLResponse)?.statusCode == 404 {
            throw NumberingError.message("등록된 채번 링크를 찾을 수 없습니다. 캠프에 새 링크를 요청하세요.")
        }
        guard let http = response as? HTTPURLResponse, 200..<300 ~= http.statusCode,
              let html = String(data: data, encoding: .utf8)
        else {
            throw NumberingError.message("채번 양식 조회 실패")
        }

        let viewURL = response.url?.absoluteString ?? normalized
        return try await Task.detached(priority: .userInitiated) {
            try GoogleFormDefinition.parse(viewURL: viewURL, html: html)
        }.value
    }

    private func normalizeFormURL(_ value: String) -> String {
        var result = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/formResponse", with: "/viewform")
        if let hash = result.firstIndex(of: "#") {
            result = String(result[..<hash])
        }
        if result.contains("docs.google.com/forms/"), let question = result.firstIndex(of: "?") {
            result = String(result[..<question])
        }
        return result
    }

    private func fuzzyMatch(_ source: String, options: [String]) -> Int? {
        guard !source.isEmpty, !options.isEmpty else { return nil }
        let key = fuzzyKey(source)
        let core = fuzzyCore(source)
        guard !key.isEmpty, !core.isEmpty else { return nil }
        let ranked: [(index: Int, score: Int)] = options.enumerated().map { index, option in
            let optionKey = fuzzyKey(option)
            let optionCore = fuzzyCore(option)
            let score: Int
            if !optionKey.isEmpty && optionKey == key {
                score = 1000
            } else if !optionCore.isEmpty && optionCore == core {
                score = 900
            } else if min(key.count, optionKey.count) >= 4 &&
                        (key.contains(optionKey) || optionKey.contains(key)) {
                score = 700
            } else if min(core.count, optionCore.count) >= 4 &&
                        (core.contains(optionCore) || optionCore.contains(core)) {
                score = 600
            } else {
                score = 0
            }
            return (index, score)
        }.sorted { $0.score > $1.score }
        guard let best = ranked.first, best.score >= 600,
              !ranked.dropFirst().contains(where: { $0.score == best.score }) else { return nil }
        return best.index
    }

    private func fuzzyKey(_ value: String) -> String {
        value.uppercased()
            .replacingOccurrences(of: #"[^0-9A-Z가-힣]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "MOBILE", with: "")
            .replacingOccurrences(of: "CAMP", with: "")
            .replacingOccurrences(of: "CENTER", with: "")
            .replacingOccurrences(of: "MB", with: "")
    }

    private func fuzzyCore(_ value: String) -> String {

        fuzzyKey(value)
            .replacingOccurrences(of: "본캠프", with: "본")
            .replacingOccurrences(of: "본센터", with: "본")
            .replacingOccurrences(of: "센터", with: "")
            .replacingOccurrences(of: "동", with: "")
            .replacingOccurrences(of: "가", with: "")
    }

    private func fillWaybillFromClipboard() {
        guard submission.isEditing, mode == .numbering, scenePhase == .active,
              clipboardAutofillEnabled, !waybillUserEdited,
              UIPasteboard.general.hasStrings else { return }
        guard let raw = UIPasteboard.general.string,
              !raw.isEmpty, raw.count <= 3000,
              !NumberingClipboardPolicy.extract(raw).isEmpty,
              raw != waybill else { return }
        waybill = raw
        clipboardHint = "복사된 운송장·주문번호 원문을 그대로 붙여넣었습니다."
    }

    private func koreaToday() -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Seoul")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: Date())
    }

    private func settlementMonth() -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul") ?? .current
        let now = Date()
        let day = calendar.component(.day, from: now)
        let target = day >= 26 ? calendar.date(byAdding: .month, value: 1, to: now) ?? now : now
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM"
        return formatter.string(from: target)
    }

    private func shortTime(_ value: String) -> String {
        value.replacingOccurrences(of: "T", with: " ").prefix(16).description

    }

    private func waveName(_ value: String) -> String {
        value.uppercased() == "WAVE1" ? "야간" : "주간"
    }
}

private enum NumberingAlertState: Identifiable {
    case error(String)

    var id: String {
        switch self {
        case .error(let message):
            return "error:\(message)"
        }
    }
}

private struct PreparedSubmission {
    let request: URLRequest
    let payload: NumberingInsertRow
    let summary: String
}

private enum Submission {
    case editing
    case confirm(PreparedSubmission)
    case sending
    case saving(UUID)
    case result(SubmissionOutcome)

    var isEditing: Bool {
        if case .editing = self { return true }
        return false
    }

    var isBusy: Bool {
        switch self {
        case .sending, .saving: return true
        default: return false
        }
    }
}

private enum SubmissionOutcome {
    case saved, historyUnconfirmed, rejected, unknown

    var title: String {
        switch self {
        case .saved, .historyUnconfirmed: return "캠프 접수 완료"
        case .rejected: return "양식 제출 미완료"
        case .unknown: return "접수 여부 확인 필요"
        }
    }

    var message: String {
        switch self {
        case .saved: return "요청을 접수하고 앱 이력에 저장했습니다."
        case .historyUnconfirmed: return "캠프에서 요청을 접수했습니다. 앱 이력 저장은 확인하지 못했습니다. 다시 제출하지 마세요."
        case .rejected: return "캠프 양식에 추가 입력이 필요하거나 제출이 거부되었습니다. 입력 내용과 양식을 확인하세요."
        case .unknown: return "접수 결과를 받지 못했습니다. 중복 요청을 피하려면 다시 제출하기 전에 캠프에 접수 여부를 확인하세요."
        }
    }
}

private enum NumberingMode: Equatable {
    case menu
    case numbering
    case returnLabel
    case history
}

private struct NumberingContext: Decodable, Identifiable {
    let camp: String
    let wave: String
    let routeLabel: String
    let driverName: String
    let coupangID: String
    let infoID: Int64?
    let deliveryLocation: String
    let numberingURL: String

    var formKey: String { numberingURL.trimmingCharacters(in: .whitespacesAndNewlines) }
    var id: String { "\(camp)|\(wave)|\(routeLabel)|\(coupangID)" }

    var route: String {
        routeLabel
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"[^0-9A-Za-z가-힣]"#, with: "", options: .regularExpression)
            .uppercased()
    }

    enum CodingKeys: String, CodingKey {
        case camp, wave
        case routeLabel = "route_label"
        case driverName = "driver_name"
        case coupangID = "driver_coupang_id"
        case infoID = "maroowell_info_id"
        case deliveryLocation = "delivery_location_name"
        case numberingURL = "numbering_url"
    }
}

private struct NumberingHistoryRow: Decodable, Identifiable {
    let id: UUID
    let requestType: String
    let settlementMonth: String?
    let requestedAt: String
    let camp: String
    let mobileCamp: String
    let driverName: String
    let coupangID: String
    let waybillNo: String?

    let quantity: Int?

    var isReturnLabel: Bool { requestType == "return_label" }

    enum CodingKeys: String, CodingKey {
        case id
        case requestType = "request_type"
        case settlementMonth = "settlement_month"
        case requestedAt = "requested_at"
        case camp
        case mobileCamp = "mobile_camp"
        case driverName = "driver_name"
        case coupangID = "coupang_id"
        case waybillNo = "waybill_no"
        case quantity
    }
}

private struct NumberingInsertRow: Encodable {
    let maroowellInfoID: Int64?
    let driverName: String
    let coupangID: String
    let requestType: String
    let waybillNo: String?
    let quantity: Int?
    let camp: String

    let mobileCamp: String

    enum CodingKeys: String, CodingKey {
        case maroowellInfoID = "maroowell_info_id"
        case driverName = "driver_name"
        case coupangID = "coupang_id"
        case requestType = "request_type"
        case waybillNo = "waybill_no"
        case quantity, camp
        case mobileCamp = "mobile_camp"
    }
}
