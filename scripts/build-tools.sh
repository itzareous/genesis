#!/bin/zsh
# The two programs the download carries for Telegram voice notes, built from pinned source so a clean Mac needs no
# Homebrew: whisper.cpp's whisper-server (speech to text, Metal built in, no libraries beside it) and a small ffmpeg
# (Ogg/Opus in and out, WAV, joining clips; LGPL parts only). Usage: scripts/build-tools.sh <out dir>
# Cached by version in build/cache/tools: a rebuild only happens when a version below changes. Needs Xcode's command-line
# tools and uv (cmake comes through uvx, nothing is installed on the Mac).
set -euo pipefail
WHISPER_VERSION=v1.9.6
FFMPEG_VERSION=n9.0.3
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="${1:?usage: build-tools.sh <out dir>}"
CACHE="$ROOT/build/cache/tools"
DONE="$CACHE/$WHISPER_VERSION-$FFMPEG_VERSION"
mkdir -p "$CACHE" "$OUT"

if [[ ! -x "$DONE/whisper-server" || ! -x "$DONE/ffmpeg" ]]; then
  SRC="$CACHE/src"
  rm -rf "$SRC" && mkdir -p "$SRC" "$DONE"
  JOBS=$(sysctl -n hw.ncpu)

  echo "Building whisper-server $WHISPER_VERSION…"
  git clone -q --depth 1 --branch "$WHISPER_VERSION" https://github.com/ggml-org/whisper.cpp.git "$SRC/whisper"
  # One binary: static libraries, Metal's shaders embedded, no SDL (that's only for live microphone examples).
  uvx --from cmake cmake -S "$SRC/whisper" -B "$SRC/whisper/build" -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
    -DGGML_METAL=ON -DGGML_METAL_EMBED_LIBRARY=ON -DGGML_NATIVE=OFF -DGGML_BLAS=ON -DWHISPER_SDL2=OFF \
    -DWHISPER_BUILD_TESTS=OFF -DWHISPER_BUILD_EXAMPLES=ON -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 >/dev/null
  uvx --from cmake cmake --build "$SRC/whisper/build" --target whisper-server -j "$JOBS" >/dev/null
  cp "$SRC/whisper/build/bin/whisper-server" "$DONE/"

  echo "Building ffmpeg $FFMPEG_VERSION (voice notes only)…"
  git clone -q --depth 1 --branch "$FFMPEG_VERSION" https://github.com/FFmpeg/FFmpeg.git "$SRC/ffmpeg"
  # Only what voice notes use: read Ogg/Opus (Telegram) and WAV (Genesis's voice), write 16 kHz WAV (for Whisper)
  # and Ogg/Opus (FFmpeg's own Opus encoder), join clips, resample. No GPL or non-free parts, no network, no libraries
  # from the Mac beyond the system's.
  (cd "$SRC/ffmpeg" && ./configure --prefix="$SRC/ffmpeg/out" --disable-everything --disable-autodetect --disable-network \
    --disable-doc --disable-ffplay --disable-ffprobe --disable-debug --enable-small --disable-shared --enable-static \
    --extra-cflags="-mmacosx-version-min=14.0" --extra-ldflags="-mmacosx-version-min=14.0" \
    --enable-protocol=file,pipe \
    --enable-demuxer=ogg,wav,mp3,mov,matroska,aac \
    --enable-muxer=ogg,opus,wav \
    --enable-decoder=opus,vorbis,mp3,aac,flac,pcm_s16le,pcm_s24le,pcm_f32le \
    --enable-encoder=opus,pcm_s16le \
    --enable-parser=opus,vorbis,aac,mpegaudio,flac \
    --enable-filter=aresample,aformat,concat,anull,atrim,volume >/dev/null)
  make -C "$SRC/ffmpeg" -j "$JOBS" ffmpeg >/dev/null 2>&1
  cp "$SRC/ffmpeg/ffmpeg" "$DONE/"
  strip "$DONE/ffmpeg" "$DONE/whisper-server" 2>/dev/null || true
  rm -rf "$SRC"
fi

cp "$DONE/whisper-server" "$DONE/ffmpeg" "$OUT/"
echo "Tools ready: whisper-server $WHISPER_VERSION, ffmpeg $FFMPEG_VERSION"
