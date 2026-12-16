import Foundation

/// Ordered schema migrations, tracked with PRAGMA user_version.
public enum Migrations {
    public static let all: [String] = [
        // v1 — core schema
        """
        CREATE TABLE sources (
            id TEXT PRIMARY KEY,
            name TEXT NOT NULL,
            website TEXT NOT NULL DEFAULT '',
            kind TEXT NOT NULL,
            url TEXT NOT NULL,
            config TEXT NOT NULL DEFAULT '{}',
            category TEXT NOT NULL,
            reliability REAL NOT NULL DEFAULT 0.7,
            refresh_minutes INTEGER NOT NULL DEFAULT 120,
            enabled INTEGER NOT NULL DEFAULT 1,
            status TEXT NOT NULL DEFAULT 'untested',
            last_success REAL,
            last_attempt REAL,
            last_error TEXT,
            consecutive_failures INTEGER NOT NULL DEFAULT 0,
            notes TEXT NOT NULL DEFAULT '',
            is_builtin INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL
        );

        CREATE TABLE articles (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            source_id TEXT NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
            url TEXT NOT NULL,
            url_hash TEXT NOT NULL UNIQUE,
            title TEXT NOT NULL,
            title_key TEXT NOT NULL DEFAULT '',
            summary TEXT NOT NULL DEFAULT '',
            content TEXT NOT NULL DEFAULT '',
            author TEXT,
            published_at REAL,
            discovered_at REAL NOT NULL,
            category TEXT NOT NULL,
            tags TEXT NOT NULL DEFAULT '[]',
            entities TEXT NOT NULL DEFAULT '[]',
            relevance REAL NOT NULL DEFAULT 0,
            score_breakdown TEXT NOT NULL DEFAULT '[]',
            is_read INTEGER NOT NULL DEFAULT 0,
            is_saved INTEGER NOT NULL DEFAULT 0,
            duplicate_of INTEGER,
            kind TEXT NOT NULL DEFAULT 'news',
            event_date REAL,
            ai_json TEXT,
            ai_text TEXT NOT NULL DEFAULT '',
            extra TEXT NOT NULL DEFAULT '{}'
        );
        CREATE INDEX idx_articles_discovered ON articles(discovered_at DESC);
        CREATE INDEX idx_articles_published ON articles(published_at DESC);
        CREATE INDEX idx_articles_category ON articles(category);
        CREATE INDEX idx_articles_source ON articles(source_id);
        CREATE INDEX idx_articles_dup ON articles(duplicate_of);

        CREATE VIRTUAL TABLE articles_fts USING fts5(
            title, summary, content, tags, entities, ai_text, source_name,
            tokenize='porter unicode61'
        );

        CREATE TABLE watchlists (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            keywords TEXT NOT NULL DEFAULT '[]',
            excluded TEXT NOT NULL DEFAULT '[]',
            organizations TEXT NOT NULL DEFAULT '[]',
            source_ids TEXT NOT NULL DEFAULT '[]',
            categories TEXT NOT NULL DEFAULT '[]',
            notify INTEGER NOT NULL DEFAULT 1,
            min_score REAL NOT NULL DEFAULT 0,
            is_builtin INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL
        );
        CREATE TABLE watch_matches (
            watchlist_id INTEGER NOT NULL REFERENCES watchlists(id) ON DELETE CASCADE,
            article_id INTEGER NOT NULL REFERENCES articles(id) ON DELETE CASCADE,
            matched_at REAL NOT NULL,
            PRIMARY KEY (watchlist_id, article_id)
        );

        CREATE TABLE monitored_pages (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            url TEXT NOT NULL UNIQUE,
            organization TEXT NOT NULL DEFAULT '',
            category TEXT NOT NULL DEFAULT 'organization',
            interval_minutes INTEGER NOT NULL DEFAULT 720,
            enabled INTEGER NOT NULL DEFAULT 1,
            last_checked REAL,
            last_changed REAL,
            last_hash TEXT,
            status TEXT NOT NULL DEFAULT 'untested',
            last_error TEXT,
            ignore_patterns TEXT NOT NULL DEFAULT '[]',
            created_at REAL NOT NULL
        );
        CREATE TABLE page_snapshots (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            page_id INTEGER NOT NULL REFERENCES monitored_pages(id) ON DELETE CASCADE,
            captured_at REAL NOT NULL,
            hash TEXT NOT NULL,
            text TEXT NOT NULL
        );
        CREATE INDEX idx_snapshots_page ON page_snapshots(page_id, captured_at DESC);
        CREATE TABLE page_changes (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            page_id INTEGER NOT NULL REFERENCES monitored_pages(id) ON DELETE CASCADE,
            detected_at REAL NOT NULL,
            old_snapshot_id INTEGER NOT NULL,
            new_snapshot_id INTEGER NOT NULL,
            added INTEGER NOT NULL,
            removed INTEGER NOT NULL,
            significance REAL NOT NULL,
            summary TEXT NOT NULL,
            diff_text TEXT NOT NULL DEFAULT '',
            ai_explanation TEXT,
            is_read INTEGER NOT NULL DEFAULT 0
        );
        CREATE VIRTUAL TABLE changes_fts USING fts5(page_name, summary, diff_text, tokenize='porter unicode61');

        CREATE TABLE research_articles (
            pmid TEXT PRIMARY KEY,
            doi TEXT,
            title TEXT NOT NULL,
            abstract TEXT NOT NULL DEFAULT '',
            journal TEXT NOT NULL DEFAULT '',
            pub_date TEXT NOT NULL DEFAULT '',
            pub_year INTEGER,
            authors TEXT NOT NULL DEFAULT '[]',
            pub_types TEXT NOT NULL DEFAULT '[]',
            study_type TEXT NOT NULL DEFAULT 'unknown',
            mesh TEXT NOT NULL DEFAULT '[]',
            fetched_at REAL NOT NULL
        );
        CREATE VIRTUAL TABLE research_fts USING fts5(pmid UNINDEXED, title, abstract, journal, authors, mesh, tokenize='porter unicode61');

        CREATE TABLE saved_searches (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            query TEXT NOT NULL,
            notify INTEGER NOT NULL DEFAULT 1,
            last_run REAL,
            last_new_count INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL
        );
        CREATE TABLE saved_search_hits (
            search_id INTEGER NOT NULL REFERENCES saved_searches(id) ON DELETE CASCADE,
            pmid TEXT NOT NULL,
            first_seen REAL NOT NULL,
            PRIMARY KEY (search_id, pmid)
        );
        CREATE TABLE collections (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            created_at REAL NOT NULL
        );
        CREATE TABLE collection_items (
            collection_id INTEGER NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
            pmid TEXT NOT NULL,
            added_at REAL NOT NULL,
            note TEXT NOT NULL DEFAULT '',
            PRIMARY KEY (collection_id, pmid)
        );

        CREATE TABLE ai_cache (
            key TEXT PRIMARY KEY,
            model TEXT NOT NULL,
            response TEXT NOT NULL,
            created_at REAL NOT NULL
        );
        CREATE TABLE ai_usage (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            at REAL NOT NULL,
            model TEXT NOT NULL,
            purpose TEXT NOT NULL,
            input_tokens INTEGER NOT NULL,
            output_tokens INTEGER NOT NULL,
            cost REAL NOT NULL,
            cached INTEGER NOT NULL DEFAULT 0
        );

        CREATE TABLE digests (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            week_start REAL NOT NULL,
            week_end REAL NOT NULL,
            generated_at REAL NOT NULL,
            markdown TEXT NOT NULL,
            used_ai INTEGER NOT NULL DEFAULT 0
        );

        CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);

        CREATE TABLE logs (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            at REAL NOT NULL,
            level TEXT NOT NULL,
            source TEXT NOT NULL,
            message TEXT NOT NULL
        );

        CREATE TABLE email_seen (
            message_id TEXT PRIMARY KEY,
            source_id TEXT NOT NULL,
            processed_at REAL NOT NULL,
            trashed INTEGER NOT NULL DEFAULT 0
        );
        """,
        // v2 — article images. image_url: where the picture came from; image_path: the cached file;
        // image_checked_at: when we last looked, so items without any image are not re-fetched every refresh.
        """
        ALTER TABLE articles ADD COLUMN image_url TEXT;
        ALTER TABLE articles ADD COLUMN image_path TEXT;
        ALTER TABLE articles ADD COLUMN image_checked_at REAL;
        CREATE INDEX idx_articles_image_pending ON articles(image_checked_at) WHERE image_checked_at IS NULL;
        """,
    ]

    public static func migrate(_ db: SQLiteDatabase) throws {
        let current = db.userVersion
        guard current < all.count else { return }
        for version in current..<all.count {
            try db.transaction {
                try db.execute(all[version])
            }
            db.userVersion = version + 1
            Log.info("Applied database migration v\(version + 1)", source: "db")
        }
    }
}
