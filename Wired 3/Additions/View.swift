//
//  View.swift
//  UDM
//
//  Created by Rafaël Warnault on 11/12/2025.
//

import SwiftUI
import WiredSwift

private struct WiredSearchFieldFocusedKey: FocusedValueKey {
    typealias Value = Binding<Bool>
}

extension FocusedValues {
    var wiredSearchFieldFocused: Binding<Bool>? {
        get { self[WiredSearchFieldFocusedKey.self] }
        set { self[WiredSearchFieldFocusedKey.self] = newValue }
    }
}

private struct WiredSearchFieldFocusModifier: ViewModifier {
    @FocusState private var isSearchFieldFocused: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 15.0, iOS 18.0, *) {
            content
                .searchFocused($isSearchFieldFocused)
                .focusedSceneValue(
                    \.wiredSearchFieldFocused,
                    Binding(
                        get: { isSearchFieldFocused },
                        set: { isSearchFieldFocused = $0 }
                    )
                )
        } else {
            content
        }
    }
}

extension View {
    /// Forces a visible toolbar background using the best API for the current OS.
    /// On macOS 26+, we skip this entirely and let the system handle liquid glass natively.
    @ViewBuilder
    func wiredToolbarBackgroundVisible() -> some View {
        #if os(macOS)
        if #available(macOS 26.0, *) {
            self // macOS 26: let the system handle toolbar glass natively
        } else if #available(macOS 15.0, *) {
            self.toolbarBackgroundVisibility(.visible, for: .windowToolbar)
        } else {
            self.toolbarBackground(.visible, for: .windowToolbar)
        }
        #else
        self.toolbarBackground(.visible, for: .navigationBar)
        #endif
    }

    /// Sets a persistent container background for the window.
    /// Using `.background` (opaque) fixes toolbar stability and
    /// prevents HSplitView separators from extending into the toolbar.
    @ViewBuilder
    func wiredContainerBackground() -> some View {
        #if os(macOS)
        if #available(macOS 26.0, *) {
            self.containerBackground(.background, for: .window)
        } else {
            self
        }
        #else
        self
        #endif
    }

    func wiredSearchFieldFocus() -> some View {
        modifier(WiredSearchFieldFocusModifier())
    }

    func errorAlert(error: Binding<Error?>,
                    source: String = "Unknown",
                    serverName: String? = nil,
                    connectionID: UUID? = nil,
                    buttonTitle: String = "OK",
                    dismiss: (() -> Void)? = nil) -> some View {
        modifier(
            ErrorAlertModifier(
                error: error,
                source: source,
                serverName: serverName,
                connectionID: connectionID,
                buttonTitle: buttonTitle,
                dismiss: dismiss
            )
        )
    }
}

struct PresentedAppError {
    let title: String
    let message: String
    let details: String
}

struct ErrorToastPayload: Identifiable, Equatable {
    enum Kind: Equatable {
        case error
        case info
    }

    let id: UUID
    let kind: Kind
    let title: String
    let message: String
    let source: String
    let serverName: String?

    init(
        id: UUID = UUID(),
        kind: Kind = .error,
        title: String,
        message: String,
        source: String,
        serverName: String?
    ) {
        self.id = id
        self.kind = kind
        self.title = title
        self.message = message
        self.source = source
        self.serverName = serverName
    }
}

@MainActor
@Observable
final class ErrorToastCenter {
    var activeToast: ErrorToastPayload?
    private var hideToastTask: Task<Void, Never>?

    func present(_ payload: ErrorToastPayload) {
        hideToastTask?.cancel()
        withAnimation(.spring(response: 0.35, dampingFraction: 0.82)) {
            activeToast = payload
        }

        hideToastTask = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self.dismiss()
            }
        }
    }

    func dismiss() {
        hideToastTask?.cancel()
        hideToastTask = nil
        withAnimation(.easeInOut(duration: 0.2)) {
            activeToast = nil
        }
    }
}

struct ErrorToastOverlay: View {
    @Environment(ErrorToastCenter.self) private var errorToastCenter

    var body: some View {
        if let activeToast = errorToastCenter.activeToast {
            ErrorToastView(
                kind: activeToast.kind,
                title: activeToast.title,
                message: activeToast.message,
                source: activeToast.source,
                serverName: activeToast.serverName,
                dismiss: {
                    errorToastCenter.dismiss()
                }
            )
            .padding(16)
            .transition(.move(edge: .trailing).combined(with: .opacity))
            .id(activeToast.id)
        }
    }
}

func presentableError(from error: Error?) -> PresentedAppError {
    var errorTitle = String(localized: "Unknown error")
    var errorMessage = ""

    if let appError = error as? WiredError {
        errorTitle = appError.title
        errorMessage = appError.message
    } else if let networkError = error as? WiredSwift.NetworkError {
        errorTitle = NSLocalizedString("Network Error", comment: "")
        errorMessage = networkError.localizedDescription
    } else if let asyncConnectionError = error as? AsyncConnectionError {
        switch asyncConnectionError {
        case .notConnected:
            errorTitle = NSLocalizedString("Not Connected", comment: "")
            errorMessage = NSLocalizedString("You are not connected to the server", comment: "")
        case .writeFailed:
            errorTitle = "Write Failed"
            errorMessage = "Write operation failed"
        case .serverError(let message):
            let wiredError = WiredError(message: message)
            errorTitle = wiredError.title
            errorMessage = wiredError.message
        }
    } else if let e = error {
        errorMessage = e.localizedDescription
    }

    if errorMessage.isEmpty {
        errorMessage = "No error message"
    }

    let nsError = error as NSError?
    let details: String
    if let nsError {
        details = "\(nsError.domain) (\(nsError.code)) - \(nsError.localizedDescription)"
    } else {
        details = errorMessage
    }

    return PresentedAppError(title: errorTitle, message: errorMessage, details: details)
}

private struct ErrorAlertModifier: ViewModifier {
    @Environment(ErrorLogStore.self) private var errorLogStore
    @Environment(ErrorToastCenter.self) private var errorToastCenter

    @Binding var error: Error?
    let source: String
    let serverName: String?
    let connectionID: UUID?
    let buttonTitle: String
    let dismiss: (() -> Void)?

    @State private var lastLoggedFingerprint: String?

    func body(content: Content) -> some View {
        _ = buttonTitle
        let presentingError = error
        let presentation = presentableError(from: presentingError)

        return content
            .onChange(of: presentingError == nil) { _, isNil in
                if isNil {
                    lastLoggedFingerprint = nil
                }
            }
            .onChange(of: error != nil, initial: true) { _, hasError in
                guard hasError, let error = presentingError else { return }
                let fingerprint = "\(source)|\(serverName ?? "")|\((error as NSError).domain)|\((error as NSError).code)|\(presentation.message)"
                guard fingerprint != lastLoggedFingerprint else { return }
                lastLoggedFingerprint = fingerprint
                errorLogStore.record(
                    error: error,
                    source: source,
                    serverName: serverName,
                    connectionID: connectionID
                )
                errorToastCenter.present(
                    ErrorToastPayload(
                        title: presentation.title,
                        message: presentation.message,
                        source: source,
                        serverName: serverName
                    )
                )

                self.error = nil
                dismiss?()
            }
    }
}

struct ErrorToastView: View {
    let kind: ErrorToastPayload.Kind
    let title: String
    let message: String
    let source: String
    let serverName: String?
    let dismiss: () -> Void

    init(
        kind: ErrorToastPayload.Kind = .error,
        title: String,
        message: String,
        source: String,
        serverName: String?,
        dismiss: @escaping () -> Void
    ) {
        self.kind = kind
        self.title = title
        self.message = message
        self.source = source
        self.serverName = serverName
        self.dismiss = dismiss
    }

    private var iconName: String {
        switch kind {
        case .error: return "exclamationmark.triangle.fill"
        case .info: return "info.circle.fill"
        }
    }

    private var accentColor: Color {
        switch kind {
        case .error: return .orange
        case .info: return .accentColor
        }
    }

    @State private var isHovered = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: iconName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(accentColor)
                .frame(width: 32, height: 32)
                .background(Circle().fill(accentColor.opacity(0.16)))

            VStack(alignment: .leading, spacing: 2) {
                Text(NSLocalizedString(title, comment: ""))
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)

                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)

                if let serverName, !serverName.isEmpty {
                    Text(serverName)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Color.primary.opacity(0.08)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .opacity(isHovered ? 1 : 0)
            .accessibilityLabel(Text("Close"))
        }
        .padding(.leading, 12)
        .padding(.trailing, 10)
        .padding(.vertical, 12)
        .frame(width: 340, alignment: .leading)
        .toastSurface()
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
    }

    private var metaLine: String {
        if let serverName, !serverName.isEmpty {
            return "\(source) • \(serverName)"
        }
        return source
    }
}

private extension View {
    /// Glass where the system has it, like the rail; a material elsewhere.
    @ViewBuilder
    func toastSurface() -> some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
#if os(macOS)
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self
                .background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 1))
                .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
        }
#else
        self
            .background(.regularMaterial, in: shape)
            .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
#endif
    }
}
