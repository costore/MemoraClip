// SPDX-License-Identifier: Apache-2.0
#include "storage/database.h"

#include <filesystem>

namespace clip {
namespace {
namespace fs = std::filesystem;
void checked(bool ok) {
    if (!ok)
        throw std::runtime_error("SQLite operation failed");
}
class Statement {
    sqlite3_stmt *stmt_ = nullptr;

  public:
    Statement(sqlite3 *db, const char *sql, std::initializer_list<Bytes> params = {}) {
        checked(sqlite3_prepare_v2(db, sql, -1, &stmt_, nullptr) == SQLITE_OK);
        int i = 0;
        for (Bytes arg : params) {
            if (sqlite3_bind_text(stmt_, ++i, arg.data(), arg.size(), SQLITE_TRANSIENT) != SQLITE_OK) {
                sqlite3_finalize(stmt_);
                throw std::runtime_error("SQLite parameter failed");
            }
        }
    }
    ~Statement() { sqlite3_finalize(stmt_); }
    Statement(const Statement &) = delete;
    Statement &operator=(const Statement &) = delete;
    bool next() {
        int rc = sqlite3_step(stmt_);
        checked(rc == SQLITE_ROW || rc == SQLITE_DONE);
        return rc == SQLITE_ROW;
    }
    int64_t integer(int index) const {
        checked(sqlite3_column_type(stmt_, index) == SQLITE_INTEGER);
        return sqlite3_column_int64(stmt_, index);
    }
    Bytes column(int index) const {
        const auto *s = sqlite3_column_text(stmt_, index);
        checked(s != nullptr);
        return {reinterpret_cast<const char *>(s),
                static_cast<size_t>(sqlite3_column_bytes(stmt_, index))};
    }
};
} // namespace

Database::Database(const std::string &root) {
    fs::create_directories(root);
    auto file = fs::canonical(root) / "clip.sqlite";
    const bool fresh = !fs::exists(file);
    if (fresh && fs::exists(fs::path(root) / "clip.db"))
        throw std::runtime_error("existing storage format is unsupported");
    try {
        int flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE;
#ifdef SQLITE_OPEN_NOFOLLOW
        flags |= SQLITE_OPEN_NOFOLLOW;
#endif
        checked(sqlite3_open_v2(file.c_str(), &db_, flags, nullptr) == SQLITE_OK);
        sqlite3_busy_timeout(db_, 3000);
        exec("PRAGMA trusted_schema=OFF; PRAGMA synchronous=FULL; PRAGMA journal_mode=WAL;");
        if (fresh) {
            exec("BEGIN EXCLUSIVE; CREATE TABLE kv (bucket TEXT NOT NULL,k TEXT NOT NULL,"
                 "v TEXT NOT NULL,PRIMARY KEY(bucket,k)) WITHOUT ROWID;"
                 "CREATE TABLE device_phones (device_id TEXT NOT NULL CHECK(length(device_id)=16),"
                 "phone_id TEXT NOT NULL CHECK(length(phone_id)=64),linked_at INTEGER NOT NULL,"
                 "PRIMARY KEY(device_id,phone_id)) WITHOUT ROWID;"
                 "CREATE INDEX device_phones_by_phone ON device_phones(phone_id,device_id);"
                 "CREATE TRIGGER limit_phones BEFORE INSERT ON device_phones "
                 "WHEN (SELECT count(*) FROM device_phones WHERE device_id=NEW.device_id)>=5 "
                 "BEGIN SELECT RAISE(ABORT,'phone_limit'); END;"
                 "PRAGMA user_version=2; COMMIT;");
        }
        Statement schema(db_, "PRAGMA user_version");
        checked(schema.next() && schema.column(0) == "2");
    } catch (...) {
        sqlite3_close(db_);
        throw;
    }
}
Database::~Database() {
    sqlite3_close(db_);
}

void Database::check() const {
    Statement s(db_, "PRAGMA integrity_check");
    checked(s.next() && s.column(0) == "ok" && !s.next());
}

void Database::exec(const char *sql) const {
    checked(sqlite3_exec(db_, sql, nullptr, nullptr, nullptr) == SQLITE_OK);
}
bool Database::linked(Bytes device, Bytes phone) const {
    Statement s(db_, "SELECT 1 FROM device_phones WHERE device_id=? AND phone_id=?", {device, phone});
    return s.next();
}

std::vector<std::string> Database::devicesForPhone(Bytes phone) const {
    Statement s(db_, "SELECT device_id FROM device_phones WHERE phone_id=? ORDER BY device_id", {phone});
    std::vector<std::string> devices;
    while (s.next())
        devices.emplace_back(s.column(0));
    return devices;
}

int Database::phoneCount(Bytes device) const {
    Statement s(db_, "SELECT count(*) FROM device_phones WHERE device_id=?", {device});
    checked(s.next());
    return std::stoi(std::string(s.column(0)));
}

Json Database::linkedPhones(Bytes device, Bytes phone) const {
    // Give every linked phone the same order even for links made in the same
    // second. Keep the stable phone identifiers inside SQLite.
    Statement rows(db_, "SELECT linked_at,phone_id=? FROM device_phones WHERE device_id=? "
                        "ORDER BY linked_at,phone_id",
                   {phone, device});
    auto phones = Json::array();
    bool linked = false;
    while (rows.next()) {
        const bool current = rows.integer(1) != 0;
        linked |= current;
        phones.push_back({{"linked_at", rows.integer(0)}, {"current", current}});
    }
    require(linked, "unauthorized");
    return phones;
}

void Database::link(Bytes device, Bytes phone) {
    require(isHex(device, 16) && isHex(phone, 64));
    if (linked(device, phone))
        return;
    require(phoneCount(device) < MaxPhones, "phone_limit");
    Statement s(db_, "INSERT INTO device_phones(device_id,phone_id,linked_at) "
                     "VALUES(?,?,strftime('%s','now'))", {device, phone});
    checked(!s.next());
}

void Database::unlink(Bytes device, Bytes phone) {
    Statement s(db_, "DELETE FROM device_phones WHERE device_id=? AND phone_id=?", {device, phone});
    checked(!s.next());
}

void Database::unlinkAll(Bytes device) {
    Statement s(db_, "DELETE FROM device_phones WHERE device_id=?", {device});
    checked(!s.next());
}

void Database::transaction(const std::function<void()> &work) {
    exec("BEGIN IMMEDIATE");
    try {
        work();
        exec("COMMIT");
    } catch (...) {
        sqlite3_exec(db_, "ROLLBACK", nullptr, nullptr, nullptr);
        throw;
    }
}
Json Database::get(Bytes bucket, Bytes key) const {
    Statement s(db_, "SELECT v FROM kv WHERE bucket=? AND k=?", {bucket, key});
    return s.next() ? parseJson(s.column(0)) : Json(nullptr);
}
void Database::put(Bytes bucket, Bytes key, const Json &value) {
    Statement s(
        db_,
        "INSERT INTO kv(bucket,k,v) VALUES (?,?,?) ON CONFLICT(bucket,k) DO UPDATE SET v=excluded.v",
        {bucket, key, value.dump()});
    checked(!s.next());
}
void Database::erase(Bytes bucket, Bytes key) {
    Statement s(db_, "DELETE FROM kv WHERE bucket=? AND k=?", {bucket, key});
    checked(!s.next());
}
void Database::scanRecordings(Bytes first, Bytes end, bool includeLive, bool includeUploads,
                              RecordingRows selection,
                              const std::function<bool(Bytes, Json, bool)> &visit) const {
    // Merge reverse primary-key ranges in one snapshot. One key can have both
    // types of preview during catch-up. The receipt always wins.
    Statement rows(db_, "SELECT k,v,0 FROM kv WHERE ?8 AND bucket=?1 AND k>=?2 AND k<?3 "
                        "UNION ALL "
                        "SELECT l.k,l.v,1 FROM kv AS l WHERE ?5 AND l.bucket=?4 AND l.k>=?2 AND l.k<?3 "
                        "AND NOT EXISTS (SELECT 1 FROM kv AS a WHERE a.bucket=?1 AND a.k=l.k) "
                        "AND (NOT ?7 OR NOT EXISTS (SELECT 1 FROM kv AS u WHERE u.bucket=?6 AND u.k=l.k)) "
                        "UNION ALL "
                        "SELECT u.k,u.v,1 FROM kv AS u WHERE ?7 AND u.bucket=?6 AND u.k>=?2 AND u.k<?3 "
                        "AND NOT EXISTS (SELECT 1 FROM kv AS a WHERE a.bucket=?1 AND a.k=u.k) "
                        "ORDER BY k DESC",
                   {Sessions, first, end, LiveSessions, includeLive ? "1" : "0",
                    Uploads, includeUploads ? "1" : "0", selection == RecordingRows::All ? "1" : "0"});
    while (rows.next()) {
        if (!visit(rows.column(0), parseJson(rows.column(1)), rows.integer(2) != 0))
            break;
    }
}
void Database::scan(Bytes bucket, Bytes first, Bytes end, const Row &row, int descendingLimit) const {
    Statement s(db_,
                descendingLimit ? "SELECT k,v FROM kv WHERE bucket=? AND k>=? AND k<? ORDER BY k DESC"
                                : "SELECT k,v FROM kv WHERE bucket=? AND k>=? AND k<? ORDER BY k",
                {bucket, first, end});
    while (s.next()) {
        row(s.column(0), parseJson(s.column(1)));
        if (descendingLimit && --descendingLimit == 0)
            break;
    }
}
} // namespace clip
