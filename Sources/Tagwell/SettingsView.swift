import AppKit
import SwiftUI

/// Tagwell > Settings (⌘,). One pane for now: the local MCP server.
struct SettingsView: View {
    let server: MCPServer

    var body: some View {
        MCPSettingsView(server: server)
            .frame(minWidth: 560, idealWidth: 620, minHeight: 420, idealHeight: 640)
    }
}

/// Settings > Local MCP server: the switch, "Allow changes", the port, the commands for Claude Code,
/// a new token and the last requests.
struct MCPSettingsView: View {
    @Bindable var server: MCPServer
    @State private var portText = ""
    @State private var confirmsNewToken = false
    @State private var copied: String?
    @State private var tokenError: String?

    var body: some View {
        Form {
            Section {
                Toggle("Serve MCP on this computer", isOn: $server.isEnabled)
                statusRow
                LabeledContent("Port") {
                    HStack {
                        TextField("Port", text: $portText, prompt: Text(String(MCPServer.defaultPort)))
                            .labelsHidden()
                            .frame(maxWidth: 90)
                            .onSubmit(applyPort)
                        Button("Apply", action: applyPort)
                            .disabled(portError != nil || Int(portText) == server.port)
                        if let portError, Int(portText) != server.port {
                            Text(portError).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                header("Local MCP server", help: "Lets AI tools on this computer, such as Claude Code, read the files open in Tagwell through the Model Context Protocol while Tagwell runs, and edit their tags when you allow changes. Only programs that can read the token file get in, and web pages are refused.")
            }

            Section {
                Toggle("Allow changes", isOn: $server.allowsChanges)
            } footer: {
                Text("Off: tools read the tags and cover art of the files you opened, search YouTube, and select files or take them off the list (never from disk). On: they may also open other files and folders, change tags, cover art and artists, plan renames and save. Changes show in the window as unsaved edits you can revert, like your own.")
            }

            Section {
                if server.runsFromTemporaryPlace {
                    Label("Tagwell runs from its disk image or a temporary place. Move it to Applications and open it there first: the stdio command below stops working when this copy is gone.", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                }
                if let stdio = server.claudeStdioCommand {
                    commandRow(stdio, name: "stdio", label: "stdio (recommended): Claude Code starts Tagwell's bridge, which reads the token by itself.")
                }
                if let http = server.claudeHTTPCommand {
                    commandRow(http, name: "http", label: "Streamable HTTP: Claude Code sends the token itself. Add the server again after a new token.")
                }
                LabeledContent("Token file") {
                    HStack {
                        Text(server.tokenFile.path)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("Show") { NSWorkspace.shared.activateFileViewerSelecting([server.tokenFile]) }
                            .disabled(!FileManager.default.fileExists(atPath: server.tokenFile.path))
                    }
                }
                Button("New Token…", role: .destructive) { confirmsNewToken = true }
                if let tokenError {
                    Text(tokenError).font(.caption).foregroundStyle(.orange)
                }
            } header: {
                header("Add it to Claude Code", help: "Both need Tagwell to run with the server on. Check it with claude mcp list. Other MCP clients start the same command, or connect to the URL with the Authorization header.")
            }

            Section("Last requests") {
                if server.recentCalls.isEmpty {
                    Text("No requests yet.").foregroundStyle(.secondary)
                } else {
                    ForEach(server.recentCalls) { call in
                        HStack {
                            Image(systemName: call.failed ? "exclamationmark.triangle" : "checkmark.circle")
                                .foregroundStyle(call.failed ? .orange : .green)
                            Text(call.tool).monospaced()
                            Spacer()
                            Text(call.date, style: .time).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { portText = String(server.port) }
        .confirmationDialog("Create a new MCP token?", isPresented: $confirmsNewToken) {
            Button("New Token", role: .destructive) {
                do {
                    try server.renewToken()
                    tokenError = nil
                } catch {
                    tokenError = "The new token could not be written: \(error.localizedDescription)"
                }
            }
        } message: {
            Text("Clients that send the current token are refused from their next request on. The stdio bridge reads the new one by itself; add HTTP clients again.")
        }
    }

    @ViewBuilder
    private var statusRow: some View {
        if let problem = server.problem {
            Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        } else {
            switch server.state {
            case .running:
                Label("Serving \(server.url ?? "")", systemImage: "circle.fill")
                    .foregroundStyle(.green)
                    .textSelection(.enabled)
            case .starting:
                Label("Starting…", systemImage: "circle.dotted")
            case .failed(let reason):
                Label(reason, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            case .stopped:
                Label("Off", systemImage: "circle").foregroundStyle(.secondary)
            }
        }
    }

    /// A section title with its explanation behind a help button.
    private func header(_ title: String, help: String) -> some View {
        HStack(spacing: 6) {
            Text(title)
            HelpButton(title: title, text: help)
        }
    }

    private var portError: String? {
        guard let port = Int(portText.trimmingCharacters(in: .whitespaces)) else { return "Enter a port number." }
        return (1024...65535).contains(port) ? nil : "Pick a port from 1024 to 65535."
    }

    private func applyPort() {
        guard portError == nil, let port = Int(portText.trimmingCharacters(in: .whitespaces)) else { return }
        server.setPort(port)
        portText = String(server.port)
    }

    private func commandRow(_ text: String, name: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.callout)
            HStack(alignment: .top) {
                ScrollView(.horizontal) {
                    Text(text)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .padding(8)
                }
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 6))
                Button(copied == name ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                    copied = name
                }
            }
        }
    }
}

/// A question-mark button after a title: the explanation opens in a popover, on click or from the keyboard.
struct HelpButton: View {
    let title: String
    let text: String
    @State private var isShown = false

    var body: some View {
        Button { isShown.toggle() } label: {
            Image(systemName: "questionmark.circle")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .accessibilityLabel("About \(title)")
        .help(text)
        .popover(isPresented: $isShown, arrowEdge: .bottom) {
            Text(text)
                .font(.callout)
                .textCase(nil)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 320, alignment: .leading)
                .padding(14)
        }
    }
}
