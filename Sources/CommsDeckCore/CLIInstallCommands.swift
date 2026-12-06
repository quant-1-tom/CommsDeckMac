//
//  CLIInstallCommands.swift
//  CommsDeckCore
//
//  The one table of install commands for the agents' command-line tools. The Accounts
//  screen shows the command so it can be copied, and its Install button runs the same
//  command in Terminal, where the owner can watch it and answer any question it asks.
//  Codex and Grok go into Comms Deck's own folder, as Set Up Comms Deck does.
//

import Foundation

public enum CLIInstallCommands {

    /// Marks where the CLI's home folder goes in a command. Replaced by a quoted path.
    public static let homePlaceholder = "{HOME}"

    /// Install commands by seat. A seat that is not listed has no known installer.
    public static let table: [String: String] = [
        "claude": "curl -fsSL https://claude.ai/install.sh | bash",
        "codex": "mkdir -p {HOME}/bin && curl -fsSL https://chatgpt.com/codex/install.sh"
            + " | CODEX_HOME={HOME} CODEX_INSTALL_DIR={HOME}/bin CODEX_NON_INTERACTIVE=true sh",
        "grok": "curl -fsSL https://x.ai/cli/unified/install.sh | bash && mkdir -p {HOME}/bin"
            + " && for f in ~/.grok/bin/grok ~/.local/bin/grok; do"
            + " if [ -x \"$f\" ]; then ln -sf \"$f\" {HOME}/bin/grok; break; fi; done",
        "vibe": "curl -LsSf https://mistral.ai/vibe/install.sh | bash",
        "devin": "curl -fsSL https://cli.devin.ai/install.sh | bash",
        "gravity": "curl -fsSL https://antigravity.google/cli/install.sh | bash",
    ]

    /// The command for `seat`, with the CLI's home folder filled in. Nil when none is known.
    public static func command(for seat: String, home: URL) -> String? {
        guard let template = table[seat] else { return nil }
        return template.replacingOccurrences(of: homePlaceholder, with: shellQuoted(home.path))
    }

    /// Wraps `text` in single quotes so a shell reads it as one word, spaces included.
    public static func shellQuoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Ends the command echo in `terminalScript`.
    static let echoDelimiter = "COMMS_DECK_INSTALL_COMMAND"

    /// A `.command` file for Terminal: removes itself, shows the command, runs it, and
    /// says how it went. Nil when the command could end the echo early.
    public static func terminalScript(name: String, command: String) -> String? {
        guard !command.split(separator: "\n").contains(where: { $0 == echoDelimiter }) else { return nil }
        let title = name.replacingOccurrences(of: "'", with: "")
        return """
        #!/bin/bash
        rm -f "$0"; rmdir "${0%/*}" 2>/dev/null
        echo 'Installing \(title) for Comms Deck. Running:'
        echo
        cat <<'\(echoDelimiter)'
        \(command)
        \(echoDelimiter)
        echo
        \(command)
        status=$?
        echo
        if [ "$status" -eq 0 ]; then
          echo 'Finished. Go back to Comms Deck; its Accounts card checks again when you return.'
        else
          echo "The installer stopped with status $status. Nothing in Comms Deck was changed."
        fi

        """
    }
}
