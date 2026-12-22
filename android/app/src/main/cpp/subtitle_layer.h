// Independent ASS/SSA subtitle pipeline.
//
// The main video renderer runs mpv with sub-visibility=no, so subtitle glyphs
// never enter the interpolated video frames.  At load time we extract the
// selected embedded ASS/SSA track (Matroska) and its embedded fonts, or read
// an external subtitle file (ASS/SSA directly, SRT converted to ASS), render
// the subtitle layer with libass at the source-frame clock, and composite it
// over the already-interpolated video frame in Vulkan.  Generated midpoint
// frames reuse the previous source frame's subtitle texture; subtitles
// therefore never participate in optical flow and cannot flicker between
// real and generated frames.
#pragma once

#include <cstdint>
#include <string>
#include <vector>

struct SubtitleFont {
  std::string name;
  std::vector<char> data;
};

struct SubtitleAssets {
  std::string script;  // full ASS script, including Dialogue events
  std::vector<SubtitleFont> fonts;
  int trackNumber = 0;
  std::string codecId;
  int dialogueCount = 0;
  std::string debugInfo;
};

// Extract the default embedded S_TEXT/ASS or S_TEXT/SSA subtitle track from
// an MKV/WebM file.  Returns false when the file has no supported text track.
bool extractMkvAssSubtitle(const char* path, SubtitleAssets* out);

// Extract the embedded ASS/SSA subtitle track matching the track mpv has
// selected.  trackTitle / trackLang come from mpv's track-list; assIndex is
// the index of the selected track among the file's ASS/SSA subtitle tracks
// (-1 when unknown).  Returns false when no track matches (the caller then
// keeps mpv's burned-in subtitles).
bool extractMkvAssSubtitleFor(const char* path, const char* trackTitle,
                              const char* trackLang, int assIndex,
                              SubtitleAssets* out);

// Read an external subtitle file into a renderable ASS script:
// .ass / .ssa files are used directly, .srt files are converted to ASS.
// Font files (*.ttf / *.otf / *.ttc) found in fontsDir are added as fallback
// fonts (MiSans / user-imported subtitle font).
bool loadExternalSubtitle(const char* path, const char* fontsDir,
                          SubtitleAssets* out);

// Append font files from a directory to fonts. Returns how many were added.
int loadFontsFromDir(const char* dir, std::vector<SubtitleFont>* fonts,
                     size_t maxTotalBytes = 64ull * 1024 * 1024);

class SubtitleRenderer {
 public:
  SubtitleRenderer() = default;
  ~SubtitleRenderer();
  SubtitleRenderer(const SubtitleRenderer&) = delete;
  SubtitleRenderer& operator=(const SubtitleRenderer&) = delete;

  bool init(const SubtitleAssets& assets, int width, int height);
  void destroy();
  bool ready() const { return renderer_ != nullptr && track_ != nullptr; }

  // Renders the subtitle frame at media time (milliseconds).  Returns true
  // when the RGBA buffer content changed.  buffer is width*height*4 bytes,
  // straight top-down RGBA with premultiplied alpha.
  bool renderAtMs(int64_t timeMs, std::vector<uint8_t>* buffer, bool* changed);

  int width() const { return width_; }
  int height() const { return height_; }

 private:
  void* library_ = nullptr;
  void* renderer_ = nullptr;
  void* track_ = nullptr;
  int width_ = 0;
  int height_ = 0;
  bool hasLastRequest_ = false;
  int64_t lastRequestMs_ = -1;
  bool lastActive_ = false;
};
