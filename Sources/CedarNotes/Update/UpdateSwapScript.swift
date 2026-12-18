import Foundation

/// Renders the production swap script. Tests inject harmless filesystem fixtures
/// without replacing the real macOS signature checker on a live machine.
enum UpdateSwapScript {
    struct Commands {
        var copy = "/usr/bin/ditto"
        var verify = "/usr/bin/codesign"
        var move = "/bin/mv"
        var open = "/usr/bin/open"
    }

    static func rollbackFolder(for app: URL) -> URL {
        URL(fileURLWithPath: app.path + ".cedarnotes-rollback", isDirectory: true)
    }

    /// Preserve the release signature byte-for-byte. Never reset privacy grants
    /// during an update. Keep an independently reachable previous app even
    /// if the new app never starts or cannot open the library.
    static func render(pid: Int32, newApp: String, target: String, log: String, bundleId: String,
                       tools: Commands = .init()) -> String {
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        return """
        #!/bin/bash
        exec >> \(q(log)) 2>&1
        echo "== update $(date)"
        if [ \(pid) -le 1 ]; then echo "invalid old app process"; exit 1; fi
        for i in $(seq 1 100); do
          kill -0 \(pid) 2>/dev/null || break
          sleep 0.3
        done
        if kill -0 \(pid) 2>/dev/null; then echo "old app still running"; exit 1; fi
        NEW=\(q(newApp))
        TARGET=\(q(target))
        if [ ! -d "$TARGET" ] || [ -L "$TARGET" ]; then echo "old app missing"; exit 1; fi
        WORK=$(/usr/bin/mktemp -d "${TARGET}.update.XXXXXXXX") || exit 1
        STAGED="$WORK/staged.app"
        ROLLBACK="${TARGET}.cedarnotes-rollback"
        BACKUP="$ROLLBACK/CedarNotes.app"
        reopen() { if [ -z "$CEDARNOTES_NO_OPEN" ]; then \(q(tools.open)) "$TARGET"; fi; }
        if [ ! -d "$NEW" ] || [ -L "$NEW" ] ||
           ! \(q(tools.copy)) "$NEW" "$STAGED" ||
           ! \(q(tools.verify)) --verify --deep --strict "$STAGED" ||
           ! REQUIREMENT=$(\(q(tools.verify)) -d -r- "$STAGED" 2>&1) ||
           ! /usr/bin/grep -Fxq \(q("designated => identifier \"" + bundleId + "\"")) <<< "$REQUIREMENT"; then
          echo "staged app is not a valid release with the expected signing requirement"
          /bin/rm -rf "$WORK"
          reopen
          exit 1
        fi
        if ! /bin/mkdir -m 700 "$ROLLBACK"; then
          echo "previous app already retained; refusing to replace it"
          /bin/rm -rf "$WORK"
          reopen
          exit 1
        fi
        if ! \(q(tools.move)) "$TARGET" "$BACKUP"; then
          /bin/rmdir "$ROLLBACK"
          /bin/rm -rf "$WORK"
          reopen
          exit 1
        fi
        if ! \(q(tools.move)) "$STAGED" "$TARGET"; then
          if \(q(tools.move)) "$BACKUP" "$TARGET"; then
            /bin/rmdir "$ROLLBACK"
            /bin/rm -rf "$WORK"
            reopen
          else
            echo "restoration failed; old app kept at $BACKUP"
          fi
          exit 1
        fi
        /bin/rm -rf "$WORK"
        echo "swapped ok; packaged signature preserved and old app retained; no privacy grants reset"
        reopen
        exit 0
        """
    }

}
