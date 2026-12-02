import UIKit

final class KeyboardViewController: UIInputViewController, UITableViewDataSource, UITableViewDelegate {
    private var otps: [CachedOtp] = []
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let statusLabel = UILabel()
    private let emptyLabel = UILabel()
    private var heightConstraint: NSLayoutConstraint?

    private static func dynamicColor(light: UInt32, dark: UInt32, alpha: CGFloat = 1.0) -> UIColor {
        UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((hex >> 16) & 0xFF) / 255.0,
                green: CGFloat((hex >> 8) & 0xFF) / 255.0,
                blue: CGFloat(hex & 0xFF) / 255.0,
                alpha: alpha
            )
        }
    }

    private let canvasColor = dynamicColor(light: 0xF7F5F0, dark: 0x121210)
    private let surfaceColor = dynamicColor(light: 0xFFFFFF, dark: 0x1C1B19)
    private let elevatedColor = dynamicColor(light: 0xEFECE5, dark: 0x262522)
    private let borderColor = dynamicColor(light: 0xDDD9D0, dark: 0x32302C)
    private let inkColor = dynamicColor(light: 0x1C1B18, dark: 0xF2EFE9)
    private let mutedColor = dynamicColor(light: 0x5A5751, dark: 0xA6A29A)
    private let accentTextColor = dynamicColor(light: 0x1F5C5B, dark: 0x5BC0BE)
    private let accentSoftColor = dynamicColor(light: 0x1F5C5B, dark: 0x5BC0BE, alpha: 0.14)

    override func viewDidLoad() {
        super.viewDidLoad()
        setupViews()
        reloadCachedOtps()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if let inputView, heightConstraint == nil {
            let hc = inputView.heightAnchor.constraint(equalToConstant: 244)
            hc.priority = UILayoutPriority(999)
            hc.isActive = true
            heightConstraint = hc
        }
        reloadCachedOtps()
        if hasFullAccess {
            refreshFromFirebase()
        }
    }

    private func setupViews() {
        view.backgroundColor = canvasColor

        let topBar = UIView()
        topBar.translatesAutoresizingMaskIntoConstraints = false
        topBar.backgroundColor = surfaceColor
        view.addSubview(topBar)

        let globeBtn = makeIconButton(systemName: "globe", accessibility: "Switch Keyboard")
        globeBtn.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)

        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = "CarryOne OTP"
        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = inkColor

        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.font = .systemFont(ofSize: 11, weight: .medium)
        statusLabel.textColor = accentTextColor
        statusLabel.textAlignment = .right

        let refreshBtn = makeIconButton(systemName: "arrow.clockwise", accessibility: "Refresh OTPs")
        refreshBtn.addTarget(self, action: #selector(onRefreshTapped), for: .touchUpInside)

        let deleteBtn = makeIconButton(systemName: "delete.left", accessibility: "Backspace")
        deleteBtn.addTarget(self, action: #selector(onDeleteTapped), for: .touchUpInside)

        topBar.addSubview(globeBtn)
        topBar.addSubview(titleLabel)
        topBar.addSubview(statusLabel)
        topBar.addSubview(refreshBtn)
        topBar.addSubview(deleteBtn)

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = canvasColor
        tableView.separatorColor = borderColor
        tableView.separatorInset = UIEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        tableView.rowHeight = 56
        tableView.dataSource = self
        tableView.delegate = self
        tableView.register(OtpRowCell.self, forCellReuseIdentifier: OtpRowCell.reuseId)
        view.addSubview(tableView)

        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.font = .systemFont(ofSize: 13, weight: .regular)
        emptyLabel.textColor = mutedColor
        emptyLabel.textAlignment = .center
        emptyLabel.numberOfLines = 0
        tableView.backgroundView = emptyLabel

        let bottomBar = UIView()
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        bottomBar.backgroundColor = surfaceColor
        view.addSubview(bottomBar)

        let nextKbBtn = makePillButton(title: "Next Keyboard", filled: false)
        nextKbBtn.addTarget(self, action: #selector(onNextKeyboardTapped), for: .touchUpInside)

        let returnBtn = makePillButton(title: "Return", filled: true)
        returnBtn.addTarget(self, action: #selector(onReturnTapped), for: .touchUpInside)

        bottomBar.addSubview(nextKbBtn)
        bottomBar.addSubview(returnBtn)

        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topBar.heightAnchor.constraint(equalToConstant: 42),

            globeBtn.leadingAnchor.constraint(equalTo: topBar.leadingAnchor, constant: 8),
            globeBtn.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            globeBtn.widthAnchor.constraint(equalToConstant: 40),
            globeBtn.heightAnchor.constraint(equalToConstant: 36),

            titleLabel.leadingAnchor.constraint(equalTo: globeBtn.trailingAnchor, constant: 6),
            titleLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            deleteBtn.trailingAnchor.constraint(equalTo: topBar.trailingAnchor, constant: -8),
            deleteBtn.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            deleteBtn.widthAnchor.constraint(equalToConstant: 40),
            deleteBtn.heightAnchor.constraint(equalToConstant: 36),

            refreshBtn.trailingAnchor.constraint(equalTo: deleteBtn.leadingAnchor, constant: -4),
            refreshBtn.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            refreshBtn.widthAnchor.constraint(equalToConstant: 40),
            refreshBtn.heightAnchor.constraint(equalToConstant: 36),

            statusLabel.leadingAnchor.constraint(greaterThanOrEqualTo: titleLabel.trailingAnchor, constant: 6),
            statusLabel.trailingAnchor.constraint(equalTo: refreshBtn.leadingAnchor, constant: -6),
            statusLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),

            tableView.topAnchor.constraint(equalTo: topBar.bottomAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: bottomBar.topAnchor),

            bottomBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bottomBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            bottomBar.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            bottomBar.heightAnchor.constraint(equalToConstant: 44),

            nextKbBtn.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor, constant: 10),
            nextKbBtn.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),
            nextKbBtn.heightAnchor.constraint(equalToConstant: 32),

            returnBtn.trailingAnchor.constraint(equalTo: bottomBar.trailingAnchor, constant: -10),
            returnBtn.centerYAnchor.constraint(equalTo: bottomBar.centerYAnchor),
            returnBtn.heightAnchor.constraint(equalToConstant: 32),
            returnBtn.widthAnchor.constraint(greaterThanOrEqualToConstant: 84),
        ])
    }

    private func makeIconButton(systemName: String, accessibility: String) -> UIButton {
        let btn = UIButton(type: .system)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.setImage(UIImage(systemName: systemName), for: .normal)
        btn.tintColor = inkColor
        btn.backgroundColor = elevatedColor
        btn.layer.cornerRadius = 6
        btn.accessibilityLabel = accessibility
        return btn
    }

    private func makePillButton(title: String, filled: Bool) -> UIButton {
        let btn = UIButton(type: .system)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.setTitle("  \(title)  ", for: .normal)
        btn.titleLabel?.font = .systemFont(ofSize: 13, weight: .semibold)
        btn.layer.cornerRadius = 6
        if filled {
            btn.backgroundColor = accentTextColor
            btn.setTitleColor(canvasColor, for: .normal)
        } else {
            btn.backgroundColor = elevatedColor
            btn.setTitleColor(inkColor, for: .normal)
        }
        return btn
    }

    private func reloadCachedOtps() {
        otps = SharedOtpStore.loadRecentOtps()
        emptyLabel.isHidden = !otps.isEmpty
        if otps.isEmpty {
            emptyLabel.text = hasFullAccess
                ? "No recent SMS OTPs yet.\nTap Refresh to check Firebase."
                : "No cached OTPs yet.\nOpen CarryOne or enable Allow Full Access."
        }
        statusLabel.text = hasFullAccess ? "Full Access" : "Cached Only"
        tableView.reloadData()
    }

    @objc private func onRefreshTapped() {
        if hasFullAccess {
            refreshFromFirebase()
        } else {
            statusLabel.text = "Needs Full Access"
            reloadCachedOtps()
        }
    }

    @objc private func onDeleteTapped() {
        textDocumentProxy.deleteBackward()
    }

    @objc private func onNextKeyboardTapped() {
        advanceToNextInputMode()
    }

    @objc private func onReturnTapped() {
        textDocumentProxy.insertText("\n")
    }

    private func refreshFromFirebase() {
        guard let cfg = SharedOtpStore.loadSharedFirebaseConfig() else {
            statusLabel.text = "Not Paired"
            return
        }
        statusLabel.text = "Syncing..."
        Task { @MainActor [weak self] in
            do {
                let fetched = try await Self.fetchLatestOtps(config: cfg)
                if !fetched.isEmpty {
                    SharedOtpStore.saveRecentOtps(fetched)
                }
                self?.otps = SharedOtpStore.loadRecentOtps()
                self?.emptyLabel.isHidden = !(self?.otps.isEmpty ?? true)
                self?.tableView.reloadData()
                self?.statusLabel.text = "Synced"
            } catch {
                self?.statusLabel.text = "Sync Error"
            }
        }
    }

    private static func fetchLatestOtps(config: FirebaseConfig) async throws -> [CachedOtp] {
        guard let encodedKey = config.apiKey.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let tokenUrl = URL(string: "https://securetoken.googleapis.com/v1/token?key=\(encodedKey)") else {
            return []
        }
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encRef = config.refreshToken.addingPercentEncoding(withAllowedCharacters: allowed) ?? config.refreshToken

        var tokReq = URLRequest(url: tokenUrl)
        tokReq.httpMethod = "POST"
        tokReq.timeoutInterval = 10
        tokReq.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        tokReq.httpBody = Data("grant_type=refresh_token&refresh_token=\(encRef)".utf8)

        let (tokData, tokResp) = try await URLSession.shared.data(for: tokReq)
        guard (tokResp as? HTTPURLResponse)?.statusCode == 200,
              let tokJson = try JSONSerialization.jsonObject(with: tokData) as? [String: Any],
              let idVal = (tokJson["id_token"] as? String) ?? (tokJson["access_token"] as? String),
              !idVal.isEmpty else {
            return []
        }

        let encUid = config.uid.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? config.uid
        var comps = URLComponents(string: "\(config.normalizedDatabaseUrl)/users/\(encUid)/messages.json")
        comps?.queryItems = [
            URLQueryItem(name: "orderBy", value: "\"timestampMs\""),
            URLQueryItem(name: "limitToLast", value: "25"),
            URLQueryItem(name: "auth", value: idVal),
        ]
        guard let dbUrl = comps?.url else { return [] }
        var dbReq = URLRequest(url: dbUrl)
        dbReq.timeoutInterval = 10
        let (msgData, msgResp) = try await URLSession.shared.data(for: dbReq)
        guard (msgResp as? HTTPURLResponse)?.statusCode == 200,
              let dict = try JSONSerialization.jsonObject(with: msgData) as? [String: Any] else {
            return []
        }

        var parsed: [SyncedMessage] = []
        for (k, v) in dict {
            if let obj = v as? [String: Any], let m = SyncedMessage.fromJSONDict(obj, id: k),
               m.direction == "incoming", !m.otpCode.isEmpty {
                parsed.append(m)
            }
        }
        parsed.sort { $0.timestampMs > $1.timestampMs }

        var unique: [CachedOtp] = []
        var seen: Set<String> = []
        for m in parsed {
            let key = "\(m.otpCode)|\(m.address)"
            if seen.insert(key).inserted {
                unique.append(CachedOtp(
                    id: m.id,
                    code: m.otpCode,
                    sender: m.displaySender,
                    carrier: m.carrier,
                    timestampMs: m.timestampMs
                ))
            }
            if unique.count >= 10 { break }
        }
        return unique
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        otps.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        guard let cell = tableView.dequeueReusableCell(withIdentifier: OtpRowCell.reuseId, for: indexPath) as? OtpRowCell else {
            return UITableViewCell()
        }
        let otp = otps[indexPath.row]
        cell.configure(
            otp: otp,
            bg: surfaceColor,
            ink: inkColor,
            muted: mutedColor,
            accent: accentTextColor,
            accentSoft: accentSoftColor
        )
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let otp = otps[indexPath.row]
        textDocumentProxy.insertText(otp.code)
        statusLabel.text = "Inserted"
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self else { return }
            self.statusLabel.text = self.hasFullAccess ? "Full Access" : "Cached Only"
        }
    }
}

private final class OtpRowCell: UITableViewCell {
    static let reuseId = "OtpRowCell"

    private let codeLabel = UILabel()
    private let metaLabel = UILabel()
    private let insertBadge = UILabel()

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        codeLabel.translatesAutoresizingMaskIntoConstraints = false
        codeLabel.font = .monospacedDigitSystemFont(ofSize: 18, weight: .bold)

        metaLabel.translatesAutoresizingMaskIntoConstraints = false
        metaLabel.font = .systemFont(ofSize: 12, weight: .regular)

        insertBadge.translatesAutoresizingMaskIntoConstraints = false
        insertBadge.text = "  Insert  "
        insertBadge.font = .systemFont(ofSize: 12, weight: .semibold)
        insertBadge.layer.cornerRadius = 4
        insertBadge.clipsToBounds = true
        insertBadge.textAlignment = .center

        contentView.addSubview(codeLabel)
        contentView.addSubview(metaLabel)
        contentView.addSubview(insertBadge)

        NSLayoutConstraint.activate([
            codeLabel.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: 14),
            codeLabel.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),

            metaLabel.leadingAnchor.constraint(equalTo: codeLabel.leadingAnchor),
            metaLabel.topAnchor.constraint(equalTo: codeLabel.bottomAnchor, constant: 2),
            metaLabel.trailingAnchor.constraint(lessThanOrEqualTo: insertBadge.leadingAnchor, constant: -8),

            insertBadge.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -14),
            insertBadge.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            insertBadge.heightAnchor.constraint(equalToConstant: 28),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(
        otp: CachedOtp,
        bg: UIColor,
        ink: UIColor,
        muted: UIColor,
        accent: UIColor,
        accentSoft: UIColor
    ) {
        backgroundColor = bg
        contentView.backgroundColor = bg
        codeLabel.textColor = ink
        codeLabel.text = otp.code
        metaLabel.textColor = muted
        metaLabel.text = "\(otp.sender) - \(otp.carrier) - \(relativeAge(ms: otp.timestampMs))"
        insertBadge.textColor = accent
        insertBadge.backgroundColor = accentSoft
    }

    private func relativeAge(ms: Int64) -> String {
        let diff = max(0, Int64(Date().timeIntervalSince1970) - (ms / 1000))
        if diff < 60 { return "\(diff)s ago" }
        if diff < 3600 { return "\(diff / 60)m ago" }
        if diff < 86400 { return "\(diff / 3600)h ago" }
        return "\(diff / 86400)d ago"
    }
}
