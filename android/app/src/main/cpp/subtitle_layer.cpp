#include "subtitle_layer.h"

#include "ass_min.h"

#include <android/log.h>
#include <dirent.h>
#include <sys/stat.h>
#include <cctype>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <algorithm>
#include <cmath>
#include <string>
#include <vector>

#include "native_log.h"

#define SUB_TAG "MakuSubtitle"
#define SLOGI(...) __android_log_print(ANDROID_LOG_INFO, SUB_TAG, __VA_ARGS__)
#define SLOGW(...) maku_log::write(ANDROID_LOG_WARN, SUB_TAG, __VA_ARGS__)
#define SLOGE(...) maku_log::write(ANDROID_LOG_ERROR, SUB_TAG, __VA_ARGS__)

namespace {

// ---- EBML / Matroska subset -------------------------------------------------
constexpr uint32_t ID_EBML = 0x1A45DFA3;
constexpr uint32_t ID_SEGMENT = 0x18538067;
constexpr uint32_t ID_INFO = 0x1549A966;
constexpr uint32_t ID_TIMESTAMP_SCALE = 0x2AD7B1;
constexpr uint32_t ID_TRACKS = 0x1654AE6B;
constexpr uint32_t ID_TRACK_ENTRY = 0xAE;
constexpr uint32_t ID_TRACK_NUMBER = 0xD7;
constexpr uint32_t ID_TRACK_TYPE = 0x83;
constexpr uint32_t ID_FLAG_DEFAULT = 0x88;
constexpr uint32_t ID_CODEC_ID = 0x86;
constexpr uint32_t ID_CODEC_PRIVATE = 0x63A2;
constexpr uint32_t ID_DEFAULT_DURATION = 0x23E383;
constexpr uint32_t ID_NAME = 0x536E;
constexpr uint32_t ID_LANGUAGE = 0x22B59C;
constexpr uint32_t ID_CONTENT_ENCODINGS = 0x6D80;
constexpr uint32_t ID_CONTENT_ENCODING = 0x6240;
constexpr uint32_t ID_CONTENT_COMPRESSION = 0x5034;
constexpr uint32_t ID_CONTENT_COMP_ALGO = 0x4254;
constexpr uint32_t ID_CONTENT_COMP_SETTINGS = 0x4255;
constexpr uint32_t ID_ATTACHMENTS = 0x1941A469;
constexpr uint32_t ID_ATTACHED_FILE = 0x61A7;
constexpr uint32_t ID_FILE_NAME = 0x466E;
constexpr uint32_t ID_FILE_MIME = 0x4660;
constexpr uint32_t ID_FILE_DATA = 0x465C;
constexpr uint32_t ID_CLUSTER = 0x1F43B675;
constexpr uint32_t ID_CLUSTER_TIMESTAMP = 0xE7;
constexpr uint32_t ID_SIMPLE_BLOCK = 0xA3;
constexpr uint32_t ID_BLOCK_GROUP = 0xA0;
constexpr uint32_t ID_BLOCK = 0xA1;
constexpr uint32_t ID_BLOCK_DURATION = 0x9B;

struct BufReader {
  const uint8_t* p = nullptr;
  size_t n = 0;
  size_t off = 0;
  size_t left() const { return off < n ? n - off : 0; }
  bool readId(uint32_t* id) {
    if (off >= n) return false;
    uint8_t f = p[off];
    int len = 1;
    while (len <= 4 && !(f & (0x80 >> (len - 1)))) ++len;
    if (len > 4 || off + (size_t)len > n) return false;
    uint32_t v = 0;
    for (int i = 0; i < len; ++i) v = (v << 8) | p[off + i];
    off += len;
    *id = v;
    return true;
  }
  bool readSize(uint64_t* size, bool* unknown) {
    if (off >= n) return false;
    uint8_t f = p[off];
    int len = 1;
    while (len <= 8 && !(f & (0x80 >> (len - 1)))) ++len;
    if (len > 8 || off + (size_t)len > n) return false;
    uint64_t v = f & (0xFF >> len);
    for (int i = 1; i < len; ++i) v = (v << 8) | p[off + i];
    bool unk = false;
    if (len == 8) unk = (v == 0x00FFFFFFFFFFFFFFULL);
    else unk = (v == ((1ULL << (7 * len)) - 1ULL));
    off += len;
    *size = v;
    if (unknown) *unknown = unk;
    return true;
  }
  bool bytes(size_t len, std::string* s) {
    if (off + len > n) return false;
    s->assign(reinterpret_cast<const char*>(p + off), len);
    off += len;
    return true;
  }
  bool bytesVec(size_t len, std::vector<char>* v) {
    if (off + len > n) return false;
    v->assign(reinterpret_cast<const char*>(p + off),
              reinterpret_cast<const char*>(p + off) + len);
    off += len;
    return true;
  }
  uint64_t uintVal(size_t len) {
    uint64_t v = 0;
    for (size_t i = 0; i < len; ++i) v = (v << 8) | p[off + i];
    off += len;
    return v;
  }
};

struct FileReader {
  FILE* f = nullptr;
  uint64_t fileSize = 0;

  bool seek(uint64_t pos) { return fseeko(f, (off_t)pos, SEEK_SET) == 0; }
  uint64_t tell() {
    off_t t = ftello(f);
    return t < 0 ? 0 : (uint64_t)t;
  }
  bool readExact(void* dst, size_t len) { return len == 0 || fread(dst, 1, len, f) == len; }
  bool readId(uint32_t* id) {
    uint8_t b0 = 0;
    if (!readExact(&b0, 1)) return false;
    int len = 1;
    while (len <= 4 && !(b0 & (0x80 >> (len - 1)))) ++len;
    if (len > 4) return false;
    uint32_t v = b0;
    for (int i = 1; i < len; ++i) {
      uint8_t b = 0;
      if (!readExact(&b, 1)) return false;
      v = (v << 8) | b;
    }
    *id = v;
    return true;
  }
  bool readSize(uint64_t* size, bool* unknown) {
    uint8_t b0 = 0;
    if (!readExact(&b0, 1)) return false;
    int len = 1;
    while (len <= 8 && !(b0 & (0x80 >> (len - 1)))) ++len;
    if (len > 8) return false;
    uint64_t v = b0 & (0xFF >> len);
    for (int i = 1; i < len; ++i) {
      uint8_t b = 0;
      if (!readExact(&b, 1)) return false;
      v = (v << 8) | b;
    }
    bool unk = false;
    if (len == 8) unk = (v == 0x00FFFFFFFFFFFFFFULL);
    else unk = (v == ((1ULL << (7 * len)) - 1ULL));
    *size = v;
    if (unknown) *unknown = unk;
    return true;
  }
  bool readUint(size_t len, uint64_t* out) {
    uint64_t v = 0;
    for (size_t i = 0; i < len; ++i) {
      uint8_t b = 0;
      if (!readExact(&b, 1)) return false;
      v = (v << 8) | b;
    }
    *out = v;
    return true;
  }
  bool readString(size_t len, std::string* out) {
    out->resize(len);
    if (len == 0) return true;
    return readExact(out->data(), len);
  }
  bool readVec(size_t len, std::vector<char>* out) {
    out->resize(len);
    if (len == 0) return true;
    return readExact(out->data(), len);
  }
  // Reads an EBML track number VINT (marker removed).
  bool readTrackVint(uint64_t* out) {
    uint8_t b0 = 0;
    if (!readExact(&b0, 1)) return false;
    int len = 1;
    while (len <= 8 && !(b0 & (0x80 >> (len - 1)))) ++len;
    if (len > 8) return false;
    uint64_t v = b0 & (0xFF >> len);
    for (int i = 1; i < len; ++i) {
      uint8_t b = 0;
      if (!readExact(&b, 1)) return false;
      v = (v << 8) | b;
    }
    *out = v;
    return true;
  }
};

struct MkvTrack {
  uint64_t number = 0;
  uint64_t type = 0;
  bool defaultFlag = true;
  std::string codecId;
  std::string codecPrivate;
  uint64_t defaultDuration = 0;
  std::string name;
  std::string language;
};

struct TopElem {
  uint32_t id = 0;
  uint64_t dataStart = 0;
  uint64_t size = 0;
};

struct SubEvent {
  int64_t startMs = 0;
  int64_t durationMs = 0;
  uint64_t seq = 0;
  std::string line;
};

void parseContentEncodings(BufReader& r, std::string* codecPrivate) {
  while (r.left() >= 2) {
    uint32_t id = 0;
    uint64_t sz = 0;
    bool unk = false;
    if (!r.readId(&id) || !r.readSize(&sz, &unk) || unk || sz > r.left()) break;
    size_t next = r.off + (size_t)sz;
    if (id == ID_CONTENT_ENCODING) {
      BufReader enc{r.p + r.off, (size_t)sz, 0};
      while (enc.left() >= 2) {
        uint32_t cid = 0;
        uint64_t csz = 0;
        bool cunk = false;
        if (!enc.readId(&cid) || !enc.readSize(&csz, &cunk) || cunk || csz > enc.left()) break;
        size_t cnext = enc.off + (size_t)csz;
        if (cid == ID_CONTENT_COMPRESSION) {
          BufReader comp{enc.p + enc.off, (size_t)csz, 0};
          uint64_t algo = 0;
          std::string settings;
          while (comp.left() >= 2) {
            uint32_t zid = 0;
            uint64_t zsz = 0;
            bool zunk = false;
            if (!comp.readId(&zid) || !comp.readSize(&zsz, &zunk) || zunk || zsz > comp.left()) break;
            size_t znext = comp.off + (size_t)zsz;
            if (zid == ID_CONTENT_COMP_ALGO && zsz <= 8) {
              uint64_t v = 0;
              for (size_t i = 0; i < (size_t)zsz; ++i) v = (v << 8) | comp.p[comp.off + i];
              algo = v;
            } else if (zid == ID_CONTENT_COMP_SETTINGS) {
              settings.assign(reinterpret_cast<const char*>(comp.p + comp.off), (size_t)zsz);
            }
            comp.off = znext;
          }
          // 3 == header stripping: prepend the stripped header bytes.
          if (algo == 3 && !settings.empty()) {
            codecPrivate->insert(0, settings);
          }
        }
        enc.off = cnext;
      }
    }
    r.off = next;
  }
}

void parseTracks(const std::vector<char>& buf, std::vector<MkvTrack>* out) {
  BufReader r{reinterpret_cast<const uint8_t*>(buf.data()), buf.size(), 0};
  while (r.left() >= 2) {
    uint32_t id = 0;
    uint64_t sz = 0;
    bool unk = false;
    if (!r.readId(&id) || !r.readSize(&sz, &unk) || unk || sz > r.left()) break;
    size_t next = r.off + (size_t)sz;
    if (id == ID_TRACK_ENTRY) {
      MkvTrack t;
      BufReader tr{r.p + r.off, (size_t)sz, 0};
      while (tr.left() >= 2) {
        uint32_t cid = 0;
        uint64_t csz = 0;
        bool cunk = false;
        if (!tr.readId(&cid) || !tr.readSize(&csz, &cunk) || cunk || csz > tr.left()) break;
        size_t cnext = tr.off + (size_t)csz;
        if (cid == ID_TRACK_NUMBER && csz <= 8) {
          t.number = tr.uintVal((size_t)csz);
        } else if (cid == ID_TRACK_TYPE && csz <= 8) {
          t.type = tr.uintVal((size_t)csz);
        } else if (cid == ID_FLAG_DEFAULT && csz <= 8) {
          t.defaultFlag = tr.uintVal((size_t)csz) != 0;
        } else if (cid == ID_DEFAULT_DURATION && csz <= 8) {
          t.defaultDuration = tr.uintVal((size_t)csz);
        } else if (cid == ID_CODEC_ID) {
          t.codecId.assign(reinterpret_cast<const char*>(tr.p + tr.off), (size_t)csz);
        } else if (cid == ID_CODEC_PRIVATE) {
          t.codecPrivate.assign(reinterpret_cast<const char*>(tr.p + tr.off), (size_t)csz);
        } else if (cid == ID_NAME) {
          t.name.assign(reinterpret_cast<const char*>(tr.p + tr.off), (size_t)csz);
        } else if (cid == ID_LANGUAGE) {
          t.language.assign(reinterpret_cast<const char*>(tr.p + tr.off), (size_t)csz);
        } else if (cid == ID_CONTENT_ENCODINGS) {
          // Reconstruct a standalone reader over the nested buffer.
          std::vector<char> tmp(reinterpret_cast<const char*>(tr.p + tr.off),
                                reinterpret_cast<const char*>(tr.p + tr.off) + csz);
          // Reconstruct a standalone reader over tmp by calling a helper.
          BufReader er{reinterpret_cast<const uint8_t*>(tmp.data()), tmp.size(), 0};
          parseContentEncodings(er, &t.codecPrivate);
        }
        tr.off = cnext;
      }
      out->push_back(std::move(t));
    }
    r.off = next;
  }
}

bool parseClusterStreaming(FileReader& fr, const TopElem& el, uint64_t timeScale,
                           uint64_t subTrack, uint64_t defaultDurationNs,
                           std::vector<SubEvent>* events, uint64_t* seq) {
  const uint64_t end = el.dataStart + el.size;
  if (!fr.seek(el.dataStart)) return false;
  int64_t clusterTs = 0;
  uint64_t blocksSeen = 0;
  while (fr.tell() < end) {
    uint32_t id = 0;
    uint64_t sz = 0;
    bool unk = false;
    if (!fr.readId(&id) || !fr.readSize(&sz, &unk)) break;
    if (unk) break;
    uint64_t dataStart = fr.tell();
    if (dataStart + sz > end) break;
    if (id == ID_CLUSTER_TIMESTAMP) {
      if (sz <= 8) {
        uint64_t v = 0;
        if (fr.readUint((size_t)sz, &v)) clusterTs = (int64_t)v;
      }
    } else if (id == ID_SIMPLE_BLOCK) {
      struct Pending {
        bool has = false;
        int64_t startMs = 0;
        std::string data;
      } block;
      const uint64_t payloadStart = dataStart;
      uint64_t track = 0;
      if (fr.readTrackVint(&track)) {
        uint8_t tc[2] = {0, 0};
        uint8_t flags = 0;
        if (fr.readExact(tc, 2) && fr.readExact(&flags, 1)) {
          uint64_t headerLen = fr.tell() - payloadStart;
          if (track == subTrack && headerLen <= sz) {
            std::string payload;
            payload.resize((size_t)(sz - headerLen));
            if (!payload.empty()) fr.readExact(payload.data(), payload.size());
            int16_t rel = (int16_t)((uint16_t(tc[0]) << 8) | tc[1]);
            int64_t ticks = clusterTs + rel;
            if (ticks < 0) ticks = 0;
            block.has = true;
            block.startMs = (ticks * (int64_t)timeScale) / 1000000LL;
            block.data = std::move(payload);
          }
        }
      }
      if (block.has) {
        // SimpleBlock has no BlockDuration. Use next-event heuristic later if
        // needed; a 2s fallback is filled in by the caller's end-time pass.
        SubEvent ev;
        ev.startMs = block.startMs;
        ev.durationMs = -1;  // SimpleBlock: duration unknown
        ev.seq = (*seq)++;
        ev.line = std::move(block.data);
        events->push_back(std::move(ev));
      }
      fr.seek(dataStart + sz);
      ++blocksSeen;
    } else if (id == ID_BLOCK_GROUP) {
      const uint64_t grpEnd = dataStart + sz;
      bool hasBlock = false;
      bool hasDuration = false;
      int64_t startMs = 0;
      int64_t durTicks = 0;
      std::string payload;
      while (fr.tell() < grpEnd) {
        uint32_t bid = 0;
        uint64_t bsz = 0;
        bool bunk = false;
        if (!fr.readId(&bid) || !fr.readSize(&bsz, &bunk) || bunk) break;
        uint64_t bStart = fr.tell();
        if (bStart + bsz > grpEnd) break;
        if (bid == ID_BLOCK) {
          uint64_t track = 0;
          if (fr.readTrackVint(&track)) {
            uint8_t tc[2] = {0, 0};
            uint8_t flags = 0;
            if (fr.readExact(tc, 2) && fr.readExact(&flags, 1)) {
              uint64_t headerLen = fr.tell() - bStart;
              if (track == subTrack && headerLen <= bsz) {
                payload.resize((size_t)(bsz - headerLen));
                if (!payload.empty()) fr.readExact(payload.data(), payload.size());
                int16_t rel = (int16_t)((uint16_t(tc[0]) << 8) | tc[1]);
                int64_t ticks = clusterTs + rel;
                if (ticks < 0) ticks = 0;
                startMs = (ticks * (int64_t)timeScale) / 1000000LL;
                hasBlock = true;
              }
            }
          }
        } else if (bid == ID_BLOCK_DURATION && bsz <= 8) {
          uint64_t v = 0;
          if (fr.readUint((size_t)bsz, &v)) {
            durTicks = (int64_t)v;
            hasDuration = true;
          }
        }
        fr.seek(bStart + bsz);
      }
      if (hasBlock) {
        SubEvent ev;
        ev.startMs = startMs;
        if (hasDuration) {
          // Keep explicit zero duration: such events (e.g. chapter markers
          // with BlockDuration=0) must stay invisible.
          ev.durationMs = (durTicks * (int64_t)timeScale) / 1000000LL;
        } else if (defaultDurationNs > 0) {
          ev.durationMs = (int64_t)(defaultDurationNs / 1000000ULL);
        } else {
          ev.durationMs = -1;
        }
        ev.seq = (*seq)++;
        ev.line = std::move(payload);
        events->push_back(std::move(ev));
      }
      fr.seek(grpEnd);
    }
    if (dataStart + sz <= fr.tell()) {
      // Defensive: always make forward progress.
      if (!fr.seek(dataStart + sz)) break;
    } else {
      fr.seek(dataStart + sz);
    }
  }
  return true;
}

void formatAssTime(int64_t ms, std::string* out) {
  if (ms < 0) ms = 0;
  // ASS uses centiseconds. Round down to match libass/mpv's frame times.
  int64_t totalCs = ms / 10;
  int cs = (int)(totalCs % 100);
  int64_t secTotal = totalCs / 100;
  int s = (int)(secTotal % 60);
  int m = (int)((secTotal / 60) % 60);
  int h = (int)(secTotal / 3600);
  char buf[32];
  snprintf(buf, sizeof(buf), "%d:%02d:%02d.%02d", h, m, s, cs);
  out->append(buf);
}

// Converts a Matroska S_TEXT/ASS block payload into an ASS Dialogue line.
std::string blockToDialogue(const std::string& payload, int64_t startMs, int64_t endMs) {
  size_t fields[8];
  size_t pos = 0;
  for (int i = 0; i < 8; ++i) {
    size_t c = payload.find(',', pos);
    if (c == std::string::npos) return {};
    fields[i] = c;
    pos = c + 1;
  }
  auto fld = [&](int i) -> std::string {
    size_t start = (i == 0) ? 0 : fields[i - 1] + 1;
    return payload.substr(start, fields[i] - start);
  };
  std::string text = payload.substr(pos);
  while (!text.empty() && (text.back() == '\r' || text.back() == '\n')) text.pop_back();
  if (text.empty()) return {};
  std::string line;
  line.reserve(text.size() + 96);
  line += "Dialogue: ";
  line += fld(1);  // Layer
  line += ",";
  formatAssTime(startMs, &line);
  line += ",";
  formatAssTime(endMs, &line);
  line += ",";
  line += fld(2);  // Style
  line += ",";
  line += fld(3);  // Name
  line += ",";
  line += fld(4);  // MarginL
  line += ",";
  line += fld(5);  // MarginR
  line += ",";
  line += fld(6);  // MarginV
  line += ",";
  line += fld(7);  // Effect
  line += ",";
  line += text;
  line += "\n";
  return line;
}

// ---- external subtitle files (ASS/SSA, SRT -> ASS) --------------------------

std::string trimWs(const std::string& s) {
  size_t a = 0, b = s.size();
  while (a < b && (s[a] == ' ' || s[a] == '\t' || s[a] == '\r' || s[a] == '\n')) ++a;
  while (b > a && (s[b - 1] == ' ' || s[b - 1] == '\t' || s[b - 1] == '\r' || s[b - 1] == '\n')) --b;
  return s.substr(a, b - a);
}

std::string lowerAscii(std::string s) {
  for (char& c : s) c = (char)std::tolower((unsigned char)c);
  return s;
}

bool endsWith(const std::string& s, const std::string& suffix) {
  return s.size() >= suffix.size() &&
         s.compare(s.size() - suffix.size(), suffix.size(), suffix) == 0;
}

std::string extensionLower(const char* path) {
  std::string p = path ? path : "";
  size_t slash = p.find_last_of("/\\");
  size_t dot = p.find_last_of('.');
  if (dot == std::string::npos || (slash != std::string::npos && dot < slash)) return {};
  return lowerAscii(p.substr(dot));
}

bool containsLower(const std::string& hay, const std::string& needleLower, size_t limit) {
  std::string lh = lowerAscii(hay.substr(0, std::min(hay.size(), limit)));
  return lh.find(needleLower) != std::string::npos;
}

std::vector<std::string> splitLines(const std::string& s) {
  std::vector<std::string> lines;
  std::string cur;
  for (char c : s) {
    if (c == '\n') {
      if (!cur.empty() && cur.back() == '\r') cur.pop_back();
      lines.push_back(cur);
      cur.clear();
    } else {
      cur += c;
    }
  }
  if (!cur.empty()) {
    if (cur.back() == '\r') cur.pop_back();
    lines.push_back(cur);
  }
  return lines;
}

// Parses "HH:MM:SS,mmm", "HH:MM:SS.mmm" or "MM:SS,mmm" into milliseconds.
int64_t parseSrtTimestamp(const std::string& in) {
  std::string s = trimWs(in);
  if (s.empty()) return -1;
  std::vector<std::string> parts;
  size_t start = 0;
  while (true) {
    size_t c = s.find(':', start);
    if (c == std::string::npos) {
      parts.push_back(s.substr(start));
      break;
    }
    parts.push_back(s.substr(start, c - start));
    start = c + 1;
  }
  if (parts.size() < 2 || parts.size() > 3) return -1;
  std::string secPart = parts.back();
  size_t fracSep = secPart.find_first_of(",.");
  std::string secStr = fracSep == std::string::npos ? secPart : secPart.substr(0, fracSep);
  std::string fracStr = fracSep == std::string::npos ? "" : secPart.substr(fracSep + 1);
  if (secStr.empty()) return -1;
  for (char c : secStr) if (!std::isdigit((unsigned char)c)) return -1;
  for (char c : fracStr) if (!std::isdigit((unsigned char)c)) return -1;
  int h = 0, m = 0, sec = 0, ms = 0;
  if (parts.size() == 3) {
    if (parts[0].empty() || parts[1].empty()) return -1;
    h = atoi(parts[0].c_str());
    m = atoi(parts[1].c_str());
  } else {
    if (parts[0].empty()) return -1;
    m = atoi(parts[0].c_str());
  }
  sec = atoi(secStr.c_str());
  if (!fracStr.empty()) {
    if (fracStr.size() > 3) fracStr = fracStr.substr(0, 3);
    while (fracStr.size() < 3) fracStr += '0';
    ms = atoi(fracStr.c_str());
  }
  return (((int64_t)h * 60 + m) * 60 + sec) * 1000 + ms;
}

// Converts SRT inline markup into ASS override tags and drops unsupported tags.
std::string srtTextToAss(std::string t) {
  static const char* kTags[][2] = {
      {"<i>", "{\\i1}"}, {"</i>", "{\\i0}"}, {"<b>", "{\\b1}"}, {"</b>", "{\\b0}"},
      {"<u>", "{\\u1}"}, {"</u>", "{\\u0}"},
  };
  for (const auto& pair : kTags) {
    std::string needle = pair[0];
    const std::string repl = pair[1];
    size_t pos = 0;
    while (true) {
      size_t hit = std::string::npos;
      for (size_t i = 0; i + needle.size() <= t.size(); ++i) {
        bool eq = true;
        for (size_t k = 0; k < needle.size(); ++k) {
          if (std::tolower((unsigned char)t[i + k]) != needle[k]) {
            eq = false;
            break;
          }
        }
        if (eq) {
          hit = i;
          break;
        }
      }
      if (hit == std::string::npos) break;
      t.replace(hit, needle.size(), repl);
      pos = hit + repl.size();
      (void)pos;
    }
  }
  // Strip remaining HTML-like tags such as <font color="...">.
  std::string out;
  out.reserve(t.size());
  bool inTag = false;
  for (size_t i = 0; i < t.size(); ++i) {
    char c = t[i];
    if (c == '<') {
      size_t close = t.find('>', i + 1);
      if (close != std::string::npos && close - i <= 64) {
        i = close;
        continue;
      }
    }
    if (c == '{' && i + 1 < t.size() && t[i + 1] == '\\') inTag = true;
    out += c;
    if (inTag && c == '}') inTag = false;
  }
  return out;
}

std::string convertSrtToAss(const std::string& raw, int* count) {
  if (count) *count = 0;
  std::vector<std::string> lines = splitLines(raw);
  struct Cue {
    int64_t startMs;
    int64_t endMs;
    std::string text;
  };
  std::vector<Cue> cues;
  size_t i = 0;
  while (i < lines.size()) {
    while (i < lines.size() && trimWs(lines[i]).empty()) ++i;
    if (i >= lines.size()) break;
    size_t timingIdx = std::string::npos;
    if (lines[i].find("-->") != std::string::npos) {
      timingIdx = i;
    } else if (i + 1 < lines.size() && lines[i + 1].find("-->") != std::string::npos) {
      timingIdx = i + 1;
    } else {
      ++i;
      continue;
    }
    const std::string& tline = lines[timingIdx];
    size_t arrow = tline.find("-->");
    std::string left = trimWs(tline.substr(0, arrow));
    std::string right = trimWs(tline.substr(arrow + 3));
    size_t sp = right.find_first_of(" \t");
    if (sp != std::string::npos) right = right.substr(0, sp);
    int64_t sMs = parseSrtTimestamp(left);
    int64_t eMs = parseSrtTimestamp(right);
    size_t j = timingIdx + 1;
    std::vector<std::string> textLines;
    while (j < lines.size() && !trimWs(lines[j]).empty()) {
      textLines.push_back(trimWs(lines[j]));
      ++j;
    }
    i = j;
    if (sMs < 0 || eMs < 0 || eMs <= sMs || textLines.empty()) continue;
    std::string text;
    for (const auto& tl : textLines) {
      if (!text.empty()) text += "\\N";
      text += srtTextToAss(tl);
    }
    if (trimWs(text).empty()) continue;
    cues.push_back({sMs, eMs, std::move(text)});
  }
  if (cues.empty()) return {};
  std::stable_sort(cues.begin(), cues.end(), [](const Cue& a, const Cue& b) {
    if (a.startMs != b.startMs) return a.startMs < b.startMs;
    return a.endMs < b.endMs;
  });
  std::string script;
  script.reserve(cues.size() * 96 + 512);
  script +=
      "[Script Info]\n"
      "ScriptType: v4.00+\n"
      "PlayResX: 1920\n"
      "PlayResY: 1080\n"
      "ScaledBorderAndShadow: yes\n"
      "WrapStyle: 0\n"
      "YCbCr Matrix: TV.709\n"
      "\n"
      "[V4+ Styles]\n"
      "Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, "
      "BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, "
      "BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding\n"
      "Style: Default,MiSans,60,&H00FFFFFF,&H000000FF,&H00000000,&H80000000,"
      "0,0,0,0,100,100,0,0,1,3,0,2,40,40,45,1\n"
      "\n"
      "[Events]\n"
      "Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\n";
  for (const auto& cue : cues) {
    script += "Dialogue: 0,";
    formatAssTime(cue.startMs, &script);
    script += ",";
    formatAssTime(cue.endMs, &script);
    script += ",Default,,0,0,0,,";
    script += cue.text;
    script += "\n";
  }
  if (count) *count = (int)cues.size();
  return script;
}

bool readWholeFile(const char* path, std::string* out, size_t maxBytes) {
  FILE* f = fopen(path, "rb");
  if (!f) return false;
  fseeko(f, 0, SEEK_END);
  off_t size = ftello(f);
  fseeko(f, 0, SEEK_SET);
  if (size <= 0 || (size_t)size > maxBytes) {
    fclose(f);
    return false;
  }
  out->resize((size_t)size);
  size_t got = fread(&(*out)[0], 1, (size_t)size, f);
  fclose(f);
  if (got != (size_t)size) {
    out->clear();
    return false;
  }
  // Strip UTF-8 BOM.
  if (out->size() >= 3 && (unsigned char)(*out)[0] == 0xEF &&
      (unsigned char)(*out)[1] == 0xBB && (unsigned char)(*out)[2] == 0xBF) {
    out->erase(0, 3);
  }
  return true;
}

}  // namespace

static bool extractMkvAssSubtitleInternal(const char* path, const char* trackTitle,
                                          const char* trackLang, int assIndex,
                                          SubtitleAssets* out) {
  if (!path || !out) return false;
  out->script.clear();
  out->fonts.clear();
  out->trackNumber = 0;
  out->codecId.clear();
  out->dialogueCount = 0;
  out->debugInfo.clear();

  FILE* f = fopen(path, "rb");
  if (!f) {
    SLOGW("open failed: %s", path);
    return false;
  }
  FileReader fr{f, 0};
  fseeko(f, 0, SEEK_END);
  fr.fileSize = fr.tell();
  fseeko(f, 0, SEEK_SET);
  if (fr.fileSize < 16) {
    fclose(f);
    return false;
  }

  // EBML header.
  uint32_t id = 0;
  uint64_t sz = 0;
  bool unk = false;
  if (!fr.readId(&id) || id != ID_EBML || !fr.readSize(&sz, &unk) || unk ||
      sz > fr.fileSize) {
    fclose(f);
    return false;
  }
  fr.seek(fr.tell() + sz);

  // Segment.
  if (!fr.readId(&id) || id != ID_SEGMENT || !fr.readSize(&sz, &unk)) {
    fclose(f);
    return false;
  }
  uint64_t segDataStart = fr.tell();
  uint64_t segEnd = unk ? fr.fileSize : std::min(fr.fileSize, segDataStart + sz);

  // Pass 1: enumerate top-level Segment children without reading payloads.
  std::vector<TopElem> elems;
  uint64_t p = segDataStart;
  while (p + 2 < segEnd) {
    if (!fr.seek(p)) break;
    uint32_t eid = 0;
    uint64_t esz = 0;
    bool eunk = false;
    if (!fr.readId(&eid) || !fr.readSize(&esz, &eunk)) break;
    uint64_t dstart = fr.tell();
    uint64_t size = eunk ? (segEnd - dstart) : esz;
    if (size > segEnd - dstart) size = segEnd - dstart;
    elems.push_back({eid, dstart, size});
    if (eunk) break;
    if (size == 0) {
      if (dstart <= p) break;
      p = dstart;
    } else {
      p = dstart + size;
    }
  }

  uint64_t timeScale = 1000000ULL;  // 1 ms default
  std::vector<MkvTrack> tracks;
  for (const auto& el : elems) {
    if (el.id == ID_INFO) {
      std::vector<char> buf(el.size);
      fr.seek(el.dataStart);
      if (fr.readExact(buf.data(), buf.size())) {
        BufReader r{reinterpret_cast<const uint8_t*>(buf.data()), buf.size(), 0};
        while (r.left() >= 2) {
          uint32_t cid = 0;
          uint64_t csz = 0;
          bool cunk = false;
          if (!r.readId(&cid) || !r.readSize(&csz, &cunk) || cunk || csz > r.left()) break;
          if (cid == ID_TIMESTAMP_SCALE && csz <= 8) {
            timeScale = r.uintVal((size_t)csz);
          }
          r.off += (size_t)csz;
        }
      }
    } else if (el.id == ID_TRACKS) {
      std::vector<char> buf(el.size);
      fr.seek(el.dataStart);
      if (fr.readExact(buf.data(), buf.size())) parseTracks(buf, &tracks);
    }
  }

  // Pick the embedded ASS/SSA subtitle track selected in mpv.  mpv's track
  // order follows the container order, so assIndex (position among ASS/SSA
  // subtitle tracks in track-list) is authoritative; a title match is used
  // when available, then language, then the file's default ASS track.
  std::vector<const MkvTrack*> candidates;
  for (const auto& t : tracks) {
    if (t.type != 17) continue;
    if (t.codecId != "S_TEXT/ASS" && t.codecId != "S_TEXT/SSA" &&
        t.codecId != "S_ASS") {
      continue;
    }
    candidates.push_back(&t);
  }
  if (candidates.empty()) {
    SLOGI("no embedded ASS/SSA subtitle track in %s", path);
    fclose(f);
    return false;
  }
  auto normLang = [](const std::string& raw) -> std::string {
    std::string l = lowerAscii(trimWs(raw));
    size_t dash = l.find_first_of("-_");
    if (dash != std::string::npos) l = l.substr(0, dash);
    if (l == "zho" || l == "chi") return "zh";
    if (l == "eng") return "en";
    if (l == "jpn") return "ja";
    if (l == "kor") return "ko";
    if (l == "fre" || l == "fra") return "fr";
    if (l == "ger" || l == "deu") return "de";
    if (l == "spa") return "es";
    if (l == "rus") return "ru";
    if (l == "ita") return "it";
    if (l == "por") return "pt";
    return l;
  };
  const MkvTrack* chosen = nullptr;
  bool selectedByHint = false;
  if (assIndex >= 0 && assIndex < (int)candidates.size()) {
    chosen = candidates[(size_t)assIndex];
    selectedByHint = true;
  }
  if (trackTitle && *trackTitle) {
    std::string want = trimWs(trackTitle);
    if (!want.empty()) {
      const MkvTrack* byName = nullptr;
      for (const MkvTrack* c : candidates) {
        if (trimWs(c->name) == want) {
          byName = c;
          break;
        }
      }
      if (byName) {
        chosen = byName;
        selectedByHint = true;
      }
    }
  }
  if (!selectedByHint && trackLang && *trackLang) {
    std::string want = normLang(trackLang);
    if (!want.empty()) {
      for (const MkvTrack* c : candidates) {
        if (normLang(c->language) == want) {
          chosen = c;
          selectedByHint = true;
          break;
        }
      }
    }
  }
  if (!selectedByHint && !(trackTitle && *trackTitle) && !(trackLang && *trackLang)) {
    for (const MkvTrack* c : candidates) {
      if (c->defaultFlag) {
        chosen = c;
        break;
      }
    }
    if (!chosen) chosen = candidates.front();
    selectedByHint = true;
  }
  if (!chosen) {
    SLOGW("no embedded ASS track matches selection (title=%s lang=%s idx=%d)",
          trackTitle ? trackTitle : "", trackLang ? trackLang : "", assIndex);
    fclose(f);
    return false;
  }
  MkvTrack track = *chosen;
  SLOGI("selected MKV subtitle track #%llu codec=%s default=%d name=%s (of %zu ASS tracks)",
        (unsigned long long)track.number, track.codecId.c_str(),
        track.defaultFlag ? 1 : 0, track.name.c_str(), candidates.size());

  // Pass 2: collect embedded fonts and subtitle blocks.
  std::vector<SubEvent> rawEvents;
  uint64_t seq = 0;
  size_t fontBytes = 0;
  for (const auto& el : elems) {
    if (el.id == ID_ATTACHMENTS) {
      uint64_t pos = el.dataStart;
      const uint64_t end = el.dataStart + el.size;
      while (pos + 2 < end) {
        if (!fr.seek(pos)) break;
        uint32_t aid = 0;
        uint64_t asz = 0;
        bool aunk = false;
        if (!fr.readId(&aid) || !fr.readSize(&asz, &aunk) || aunk) break;
        uint64_t aStart = fr.tell();
        if (aStart + asz > end) break;
        if (aid == ID_ATTACHED_FILE) {
          std::string name;
          std::vector<char> data;
          uint64_t q = aStart;
          const uint64_t aEnd = aStart + asz;
          while (q + 2 < aEnd) {
            if (!fr.seek(q)) break;
            uint32_t cid = 0;
            uint64_t csz = 0;
            bool cunk = false;
            if (!fr.readId(&cid) || !fr.readSize(&csz, &cunk) || cunk) break;
            uint64_t cStart = fr.tell();
            if (cStart + csz > aEnd) break;
            if (cid == ID_FILE_NAME) {
              fr.readString((size_t)csz, &name);
            } else if (cid == ID_FILE_DATA) {
              if (fontBytes + csz <= 160ULL * 1024 * 1024) {
                fr.readVec((size_t)csz, &data);
                fontBytes += (size_t)csz;
              }
            }
            q = cStart + csz;
          }
          if (!name.empty() && !data.empty()) {
            SubtitleFont font;
            font.name = std::move(name);
            font.data = std::move(data);
            out->fonts.push_back(std::move(font));
          }
        }
        pos = aStart + asz;
      }
    } else if (el.id == ID_CLUSTER) {
      parseClusterStreaming(fr, el, timeScale, track.number, track.defaultDuration,
                            &rawEvents, &seq);
    }
  }

  // Sort by timestamp and synthesize lines.
  std::sort(rawEvents.begin(), rawEvents.end(), [](const SubEvent& a, const SubEvent& b) {
    if (a.startMs != b.startMs) return a.startMs < b.startMs;
    return a.seq < b.seq;
  });
  std::string script = track.codecPrivate;
  if (script.empty()) return false;
  if (script.find("[Events]") == std::string::npos) {
    if (!script.empty() && script.back() != '\n') script += "\n";
    script += "[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, "
              "MarginV, Effect, Text\n";
  }
  if (!script.empty() && script.back() != '\n') script += "\n";

  int dialogCount = 0;
  for (size_t i = 0; i < rawEvents.size(); ++i) {
    int64_t start = rawEvents[i].startMs;
    int64_t dur = rawEvents[i].durationMs;
    if (dur == 0) continue;  // explicit zero-length marker: not displayed
    if (dur < 0) {
      // Missing duration: end at the next event start.
      int64_t nextStart = 0;
      for (size_t j = i + 1; j < rawEvents.size(); ++j) {
        if (rawEvents[j].startMs > start) {
          nextStart = rawEvents[j].startMs;
          break;
        }
      }
      dur = (nextStart > start) ? (nextStart - start) : 2000;
    }
    std::string line = blockToDialogue(rawEvents[i].line, start, start + dur);
    if (!line.empty()) {
      script += line;
      ++dialogCount;
    }
  }
  if (dialogCount == 0) {
    SLOGW("subtitle track #%llu has no dialogue events", (unsigned long long)track.number);
    fclose(f);
    return false;
  }

  out->script = std::move(script);
  out->trackNumber = (int)track.number;
  out->codecId = track.codecId;
  out->dialogueCount = dialogCount;
  out->debugInfo = "events=" + std::to_string(rawEvents.size()) +
                   " fonts=" + std::to_string(out->fonts.size()) +
                   " scale=" + std::to_string(timeScale);
  SLOGI("extracted ASS track #%d: %d dialogues, %zu fonts, %zu bytes script (%s)",
        out->trackNumber, dialogCount, out->fonts.size(), out->script.size(),
        out->debugInfo.c_str());
  fclose(f);
  return true;
}

bool extractMkvAssSubtitle(const char* path, SubtitleAssets* out) {
  return extractMkvAssSubtitleInternal(path, nullptr, nullptr, -1, out);
}

bool extractMkvAssSubtitleFor(const char* path, const char* trackTitle,
                              const char* trackLang, int assIndex,
                              SubtitleAssets* out) {
  return extractMkvAssSubtitleInternal(path, trackTitle, trackLang, assIndex, out);
}

int loadFontsFromDir(const char* dir, std::vector<SubtitleFont>* fonts,
                     size_t maxTotalBytes) {
  if (!dir || !*dir || !fonts) return 0;
  DIR* d = opendir(dir);
  if (!d) return 0;
  size_t total = 0;
  for (const auto& f : *fonts) total += f.data.size();
  int added = 0;
  struct dirent* e = nullptr;
  while ((e = readdir(d)) != nullptr) {
    std::string name = e->d_name;
    if (name.empty() || name[0] == '.') continue;
    std::string lower = lowerAscii(name);
    if (!endsWith(lower, ".ttf") && !endsWith(lower, ".otf") &&
        !endsWith(lower, ".ttc")) {
      continue;
    }
    std::string full = std::string(dir) + "/" + name;
    struct stat st{};
    if (stat(full.c_str(), &st) != 0 || !S_ISREG(st.st_mode) || st.st_size <= 0) {
      continue;
    }
    if (total + (size_t)st.st_size > maxTotalBytes) {
      SLOGW("font skipped (font budget full): %s", name.c_str());
      continue;
    }
    FILE* f = fopen(full.c_str(), "rb");
    if (!f) continue;
    SubtitleFont font;
    font.name = name;
    font.data.resize((size_t)st.st_size);
    size_t got = fread(font.data.data(), 1, font.data.size(), f);
    fclose(f);
    if (got != font.data.size()) continue;
    total += got;
    fonts->push_back(std::move(font));
    ++added;
  }
  closedir(d);
  return added;
}

bool loadExternalSubtitle(const char* path, const char* fontsDir,
                          SubtitleAssets* out) {
  if (!path || !out) return false;
  out->script.clear();
  out->fonts.clear();
  out->trackNumber = 0;
  out->codecId.clear();
  out->dialogueCount = 0;
  out->debugInfo.clear();

  std::string raw;
  if (!readWholeFile(path, &raw, 64ull * 1024 * 1024)) {
    SLOGW("external subtitle open failed: %s", path);
    return false;
  }
  const std::string ext = extensionLower(path);
  const bool looksAss = containsLower(raw, "[events]", 512 * 1024) &&
                        (containsLower(raw, "[script info]", 512 * 1024) ||
                         containsLower(raw, "[v4+ styles]", 512 * 1024) ||
                         containsLower(raw, "[v4 styles]", 512 * 1024));
  const bool looksSrt = raw.find("-->") != std::string::npos;
  std::string script;
  int dialogues = 0;
  std::string kind;
  if (ext == ".ass" || ext == ".ssa" || looksAss) {
    script = raw;
    // Count Dialogue lines to reject empty/unusable scripts.
    std::vector<std::string> lines = splitLines(raw);
    for (const auto& l : lines) {
      if (l.compare(0, 9, "Dialogue:") == 0) ++dialogues;
    }
    kind = "ass";
    if (dialogues == 0) {
      SLOGW("ASS/SSA script has no Dialogue lines: %s", path);
      return false;
    }
  } else if (ext == ".srt" || looksSrt) {
    script = convertSrtToAss(raw, &dialogues);
    kind = "srt->ass";
    if (dialogues == 0 || script.empty()) {
      SLOGW("SRT conversion produced no cues: %s", path);
      return false;
    }
  } else {
    SLOGW("unsupported external subtitle format (%s): %s", ext.c_str(), path);
    return false;
  }

  if (fontsDir && *fontsDir) loadFontsFromDir(fontsDir, &out->fonts);
  out->script = std::move(script);
  out->codecId = kind;
  out->dialogueCount = dialogues;
  out->debugInfo = "external";
  SLOGI("external subtitle loaded: %s dialogues=%d fonts=%zu script=%zu bytes",
        path, dialogues, out->fonts.size(), out->script.size());
  return true;
}

// ---- libass renderer --------------------------------------------------------
SubtitleRenderer::~SubtitleRenderer() { destroy(); }

void SubtitleRenderer::destroy() {
  if (renderer_) {
    ass_renderer_done(static_cast<ASS_Renderer*>(renderer_));
    renderer_ = nullptr;
  }
  if (track_) {
    ass_free_track(static_cast<ASS_Track*>(track_));
    track_ = nullptr;
  }
  if (library_) {
    ass_library_done(static_cast<ASS_Library*>(library_));
    library_ = nullptr;
  }
  width_ = height_ = 0;
  hasLastRequest_ = false;
  lastRequestMs_ = -1;
  lastActive_ = false;
}

bool SubtitleRenderer::init(const SubtitleAssets& assets, int width, int height) {
  destroy();
  if (assets.script.empty() || width <= 0 || height <= 0) return false;
  width_ = width;
  height_ = height;
  ASS_Library* lib = ass_library_init();
  if (!lib) {
    SLOGE("ass_library_init failed");
    return false;
  }
  library_ = lib;
  ass_set_extract_fonts(lib, 1);
  ass_set_fonts_dir(lib, "/system/fonts");
  for (const auto& f : assets.fonts) {
    if (!f.name.empty() && !f.data.empty()) {
      ass_add_font(lib, f.name.c_str(), f.data.data(), (int)f.data.size());
    }
  }
  std::vector<char> buf(assets.script.begin(), assets.script.end());
  ASS_Track* track = ass_read_memory(lib, buf.data(), buf.size(), "UTF-8");
  if (!track) {
    SLOGE("ass_read_memory failed");
    destroy();
    return false;
  }
  track_ = track;
  ASS_Renderer* rend = ass_renderer_init(lib);
  if (!rend) {
    SLOGE("ass_renderer_init failed");
    destroy();
    return false;
  }
  renderer_ = rend;
  ass_set_frame_size(rend, width, height);
  ass_set_storage_size(rend, width, height);
  ass_set_pixel_aspect(rend, 1.0);
  ass_set_margins(rend, 0, 0, 0, 0);
  ass_set_use_margins(rend, 0);
  // ASS_FONTPROVIDER_AUTODETECT == 1. Embedded MKV fonts are already added
  // above; /system/fonts is used as a fallback for unembedded families.
  ass_set_fonts(rend, nullptr, "sans-serif", 1, nullptr, 1);
  SLOGI("libass %d ready: %dx%d, %zu fonts, %zu script bytes",
        ass_library_version(), width_, height_, assets.fonts.size(),
        assets.script.size());
  return true;
}

bool SubtitleRenderer::renderAtMs(int64_t timeMs, std::vector<uint8_t>* buffer,
                                  bool* changed) {
  if (changed) *changed = false;
  if (!renderer_ || !track_ || !buffer) return false;
  if (timeMs < 0) timeMs = 0;

  // The generated midpoint frame reuses the previous real frame's subtitle
  // texture; only recompute when the requested source-frame time moves.
  if (hasLastRequest_ && timeMs == lastRequestMs_ && !buffer->empty()) {
    return true;
  }

  int detect = 0;
  ASS_Image* img = ass_render_frame(static_cast<ASS_Renderer*>(renderer_),
                                    static_cast<ASS_Track*>(track_), (long long)timeMs,
                                    &detect);
  hasLastRequest_ = true;
  lastRequestMs_ = timeMs;
  const size_t need = (size_t)width_ * (size_t)height_ * 4;
  if (buffer->size() != need) buffer->assign(need, 0);

  if (!img) {
    if (!lastActive_) return true;
    std::fill(buffer->begin(), buffer->end(), 0);
    lastActive_ = false;
    if (changed) *changed = true;
    return true;
  }

  // libass may return the same glyph list with detect=0 for a static subtitle.
  if (detect == 0 && lastActive_ && !buffer->empty()) {
    return true;
  }

  std::fill(buffer->begin(), buffer->end(), 0);
  uint8_t* dstBase = buffer->data();
  for (ASS_Image* im = img; im; im = im->next) {
    if (!im->bitmap || im->w <= 0 || im->h <= 0) continue;
    const uint32_t color = im->color;
    // libass packs ASS_Image.color as RGBA in memory order:
    // r<<24 | g<<16 | b<<8 | transparency (0 = opaque).
    const int sr = (int)((color >> 24) & 0xFF);
    const int sg = (int)((color >> 16) & 0xFF);
    const int sb = (int)((color >> 8) & 0xFF);
    const int ca = (int)(color & 0xFF);
    const int colorOpacity = 255 - ca;  // libass stores transparency
    for (int y = 0; y < im->h; ++y) {
      const int dy = im->dst_y + y;
      if (dy < 0 || dy >= height_) continue;
      const uint8_t* srcRow = im->bitmap + (size_t)y * (size_t)im->stride;
      uint8_t* dstRow = dstBase + (size_t)dy * (size_t)width_ * 4;
      for (int x = 0; x < im->w; ++x) {
        const int dx = im->dst_x + x;
        if (dx < 0 || dx >= width_) continue;
        const int cov = srcRow[x];
        if (cov == 0 || colorOpacity == 0) continue;
        const int a = (cov * colorOpacity + 127) / 255;
        if (a <= 0) continue;
        const int inv = 255 - a;
        uint8_t* d = dstRow + (size_t)dx * 4;
        // Source-over with premultiplied alpha.
        const int pr = (sr * a + 127) / 255;
        const int pg = (sg * a + 127) / 255;
        const int pb = (sb * a + 127) / 255;
        d[0] = (uint8_t)std::min(255, pr + (d[0] * inv + 127) / 255);
        d[1] = (uint8_t)std::min(255, pg + (d[1] * inv + 127) / 255);
        d[2] = (uint8_t)std::min(255, pb + (d[2] * inv + 127) / 255);
        d[3] = (uint8_t)std::min(255, a + (d[3] * inv + 127) / 255);
      }
    }
  }
  lastActive_ = true;
  if (changed) *changed = true;
  return true;
}
