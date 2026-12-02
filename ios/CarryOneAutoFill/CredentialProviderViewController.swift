import AuthenticationServices
import UIKit

final class CredentialProviderViewController: ASCredentialProviderViewController, UITableViewDataSource, UITableViewDelegate {
    private var otps: [CachedOtp] = []
    private var isTextInsertMode: Bool = false
    private let tableView = UITableView(frame: .zero, style: .plain)
    private let emptyLabel = UILabel()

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
    private let borderColor = dynamicColor(light: 0xDDD9D0, dark: 0x32302C)
    private let inkColor = dynamicColor(light: 0x1C1B18, dark: 0xF2EFE9)
    private let mutedColor = dynamicColor(light: 0x5A5751, dark: 0xA6A29A)
    private let accentTextColor = dynamicColor(light: 0x1F5C5B, dark: 0x5BC0BE)

    override func viewDidLoad() {
        super.viewDidLoad()
        setupViews()
    }

    override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        isTextInsertMode = false
        reloadOtps()
    }

    @available(iOS 18.0, *)
    override func prepareOneTimeCodeCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        isTextInsertMode = false
        reloadOtps()
    }

    @available(iOS 18.0, *)
    override func prepareInterfaceForUserChoosingTextToInsert() {
        isTextInsertMode = true
        reloadOtps()
    }

    override func prepareInterfaceToProvideCredential(for credentialRequest: ASCredentialRequest) {
        isTextInsertMode = false
        if #available(iOS 18.0, *), credentialRequest is ASOneTimeCodeCredentialRequest {
            let otps = SharedOtpStore.loadRecentOtps()
            let recId = credentialRequest.credentialIdentity.recordIdentifier
            if let match = otps.first(where: { $0.id == recId }) ?? otps.first {
                extensionContext.completeOneTimeCodeRequest(
                    using: ASOneTimeCodeCredential(code: match.code),
                    completionHandler: nil
                )
                return
            }
        }
        reloadOtps()
    }

    override func provideCredentialWithoutUserInteraction(for credentialRequest: ASCredentialRequest) {
        if #available(iOS 18.0, *), credentialRequest is ASOneTimeCodeCredentialRequest {
            let otps = SharedOtpStore.loadRecentOtps()
            let recId = credentialRequest.credentialIdentity.recordIdentifier
            if let match = otps.first(where: { $0.id == recId }) ?? otps.first {
                extensionContext.completeOneTimeCodeRequest(
                    using: ASOneTimeCodeCredential(code: match.code),
                    completionHandler: nil
                )
                return
            }
        }
        extensionContext.cancelRequest(withError: NSError(
            domain: ASExtensionErrorDomain,
            code: ASExtensionError.credentialIdentityNotFound.rawValue
        ))
    }

    private func reloadOtps() {
        otps = SharedOtpStore.loadRecentOtps()
        emptyLabel.isHidden = !otps.isEmpty
        tableView.reloadData()
    }

    private func setupViews() {
        view.backgroundColor = canvasColor

        let header = UIView()
        header.translatesAutoresizingMaskIntoConstraints = false
        header.backgroundColor = surfaceColor
        view.addSubview(header)

        let titleLabel = UILabel()
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.text = "CarryOne OTP"
        titleLabel.font = .systemFont(ofSize: 16, weight: .semibold)
        titleLabel.textColor = inkColor

        let cancelBtn = UIButton(type: .system)
        cancelBtn.translatesAutoresizingMaskIntoConstraints = false
        cancelBtn.setTitle("Cancel", for: .normal)
        cancelBtn.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
        cancelBtn.tintColor = accentTextColor
        cancelBtn.addTarget(self, action: #selector(onCancel), for: .touchUpInside)

        header.addSubview(titleLabel)
        header.addSubview(cancelBtn)

        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.backgroundColor = canvasColor
        tableView.separatorColor = borderColor
        tableView.rowHeight = 58
        tableView.dataSource = self
        tableView.delegate = self
        view.addSubview(tableView)

        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        emptyLabel.text = "No recent SMS OTP codes available."
        emptyLabel.font = .systemFont(ofSize: 14, weight: .regular)
        emptyLabel.textColor = mutedColor
        emptyLabel.textAlignment = .center
        tableView.backgroundView = emptyLabel

        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 50),

            titleLabel.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 16),
            titleLabel.centerYAnchor.constraint(equalTo: header.centerYAnchor),

            cancelBtn.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -16),
            cancelBtn.centerYAnchor.constraint(equalTo: header.centerYAnchor),

            tableView.topAnchor.constraint(equalTo: header.bottomAnchor),
            tableView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    @objc private func onCancel() {
        extensionContext.cancelRequest(withError: NSError(
            domain: ASExtensionErrorDomain,
            code: ASExtensionError.userCanceled.rawValue
        ))
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        otps.count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = UITableViewCell(style: .subtitle, reuseIdentifier: "AutoFillOtpCell")
        let otp = otps[indexPath.row]
        cell.backgroundColor = surfaceColor
        cell.textLabel?.text = otp.code
        cell.textLabel?.font = .monospacedDigitSystemFont(ofSize: 18, weight: .bold)
        cell.textLabel?.textColor = inkColor
        cell.detailTextLabel?.text = "\(otp.sender) - \(otp.carrier)"
        cell.detailTextLabel?.font = .systemFont(ofSize: 13)
        cell.detailTextLabel?.textColor = mutedColor
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        let otp = otps[indexPath.row]
        if #available(iOS 18.0, *) {
            if isTextInsertMode {
                extensionContext.completeRequest(withTextToInsert: otp.code, completionHandler: nil)
            } else {
                extensionContext.completeOneTimeCodeRequest(
                    using: ASOneTimeCodeCredential(code: otp.code),
                    completionHandler: nil
                )
            }
        } else {
            onCancel()
        }
    }
}
