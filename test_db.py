"""Validate the exact SQL from Database.swift against real SQLite + FTS5."""
import sqlite3, sys, time

db = sqlite3.connect(":memory:")
c = db.cursor()
c.execute("PRAGMA foreign_keys = ON;")  # same as Database.swift init

# Schema copied verbatim from Database.swift migrate()
stmts = [
"""CREATE TABLE IF NOT EXISTS meetings (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    started_at REAL NOT NULL,
    ended_at REAL,
    app_name TEXT NOT NULL DEFAULT '',
    title TEXT NOT NULL DEFAULT '',
    summary TEXT NOT NULL DEFAULT '',
    status TEXT NOT NULL DEFAULT 'recording'
);""",
"""CREATE TABLE IF NOT EXISTS segments (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    meeting_id INTEGER NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
    t REAL NOT NULL,
    channel TEXT NOT NULL,
    text TEXT NOT NULL
);""",
"CREATE INDEX IF NOT EXISTS idx_segments_meeting ON segments(meeting_id, t);",
"""CREATE VIRTUAL TABLE IF NOT EXISTS segments_fts USING fts5(
    text,
    content='segments',
    content_rowid='id'
);""",
"""CREATE TRIGGER IF NOT EXISTS segments_ai AFTER INSERT ON segments BEGIN
    INSERT INTO segments_fts(rowid, text) VALUES (new.id, new.text);
END;""",
"""CREATE TRIGGER IF NOT EXISTS segments_ad AFTER DELETE ON segments BEGIN
    INSERT INTO segments_fts(segments_fts, rowid, text) VALUES ('delete', old.id, old.text);
END;""",
"""CREATE TRIGGER IF NOT EXISTS segments_au AFTER UPDATE ON segments BEGIN
    INSERT INTO segments_fts(segments_fts, rowid, text) VALUES ('delete', old.id, old.text);
    INSERT INTO segments_fts(rowid, text) VALUES (new.id, new.text);
END;""",
"""CREATE TABLE IF NOT EXISTS speakers (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    meeting_id INTEGER NOT NULL REFERENCES meetings(id) ON DELETE CASCADE,
    label TEXT NOT NULL,
    display_name TEXT NOT NULL DEFAULT ''
);""",
]
for s in stmts:
    c.execute(s)

now = time.time()
# createMeeting
c.execute("INSERT INTO meetings (started_at, app_name, title, status) VALUES (?, ?, ?, 'recording');",
          (now, "Zoom", "Zoom call, Nov 30"))
mid = c.lastrowid
# addSegment
segs = [(0.0, "You", "Hey Justin, can you walk me through the revenue numbers?"),
        (4.2, "Others", "Sure, we closed the quarter at two point one million ARR."),
        (9.8, "You", "And what is the churn looking like?"),
        (14.0, "Others", "Churn is down to three percent after the onboarding revamp.")]
for t, ch, tx in segs:
    c.execute("INSERT INTO segments (meeting_id, t, channel, text) VALUES (?, ?, ?, ?);", (mid, t, ch, tx))
# endMeeting
c.execute("UPDATE meetings SET ended_at = ?, status = 'done' WHERE id = ?;", (now + 1800, mid))
# setSummary
c.execute("UPDATE meetings SET summary = ? WHERE id = ?;", ("Discussed revenue (2.1M ARR) and churn (3%).", mid))
# relabelSegments (rename Others -> Justin)
c.execute("UPDATE segments SET channel = ? WHERE meeting_id = ? AND channel = ?;", ("Justin", mid, "Others"))
# meetings()
rows = c.execute("SELECT id, started_at, ended_at, app_name, title, summary, status FROM meetings ORDER BY started_at DESC;").fetchall()
assert len(rows) == 1 and rows[0][6] == "done", rows
# segments()
rows = c.execute("SELECT id, meeting_id, t, channel, text FROM segments WHERE meeting_id = ? ORDER BY t, id;", (mid,)).fetchall()
assert len(rows) == 4 and rows[1][3] == "Justin", rows
# search() — replicate Swift term quoting
def search(query, limit=50):
    trimmed = query.strip()
    if not trimmed:
        return []
    terms = ['"' + t.replace('"', '""') + '"' for t in trimmed.replace("\n", " ").split(" ")]
    match = " ".join(terms)
    sql = """
    SELECT s.id, s.meeting_id, m.title, m.started_at, s.channel, s.t,
           snippet(segments_fts, 0, '[', ']', '...', 12)
    FROM segments_fts
    JOIN segments s ON s.id = segments_fts.rowid
    JOIN meetings m ON m.id = s.meeting_id
    WHERE segments_fts MATCH ?
    ORDER BY rank
    LIMIT ?;
    """
    return c.execute(sql, (match, limit)).fetchall()

hits = search("churn")
assert len(hits) == 2 and "churn" in hits[0][6].lower(), hits
hits = search("revenue numbers")
assert len(hits) >= 1, hits
hits = search("nonexistentterm")
assert hits == [], hits
# deleteMeeting: app deletes the meeting row only; FK cascade + FTS trigger do the rest
c.execute("DELETE FROM meetings WHERE id = ?;", (mid,))
left = c.execute("SELECT COUNT(*) FROM segments WHERE meeting_id = ?;", (mid,)).fetchone()[0]
assert left == 0
fts_left = c.execute("SELECT COUNT(*) FROM segments_fts;").fetchone()[0]
assert fts_left == 0, fts_left
print("delete leaves no orphaned segments or FTS rows")
db.commit()
print("ALL SQL TESTS PASSED")
sys.exit(0)
