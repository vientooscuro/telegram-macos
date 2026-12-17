#!/bin/bash

set -e
set -x


SOURCE_DIR=$1

BUILD_DIR=$(echo "$(cd "$(dirname "$3")"; pwd -P)/$(basename "$3")")
BUILD_DIR="${BUILD_DIR}build/"

FAT="${BUILD_DIR}ffmpeg"

SCRATCH="${BUILD_DIR}scratch"
THIN="${BUILD_DIR}thin"

PKG_CONFIG="$SOURCE_DIR/pkg-config"






mkdir -p "$BUILD_DIR" || true


LIBOPUS_PATH="${BUILD_DIR}../../libopus/build/libopus"
LIBVPX_PATH="${BUILD_DIR}../../libvpx/build/libvpx"
LIBDAV1D_PATH="${BUILD_DIR}../../dav1d/build/dav1d"

FF_VERSION="8.1.4"
SOURCE="$SOURCE_DIR/ffmpeg-$FF_VERSION"
if [ ! -r "$SOURCE/configure" ]; then
    ROOT_DIR=$(CDPATH= cd "$(dirname "$0")/../../.." && pwd)
    SOURCE_CACHE="$ROOT_DIR/.build/public-sources"
    SOURCE="$SOURCE_CACHE/ffmpeg-$FF_VERSION"
    REVISION=b591b1fc0f69af869a2462963b96ef8aeeb456b6
    if [ ! -d "$SOURCE/.git" ]; then
        mkdir -p "$SOURCE_CACHE"
        STAGE=$(mktemp -d "$SOURCE_CACHE/ffmpeg-$FF_VERSION.XXXXXX")
        trap 'rm -rf "$STAGE"' EXIT
        git -C "$STAGE" init --quiet
        git -C "$STAGE" fetch --no-tags --depth=1 https://github.com/FFmpeg/FFmpeg "$REVISION"
        git -C "$STAGE" switch --quiet --detach "$REVISION"
        python3 - "$STAGE" "$SOURCE" <<'PY'
import errno
import os
import sys

try:
    os.rename(sys.argv[1], sys.argv[2])
except OSError as error:
    if error.errno not in (errno.EEXIST, errno.ENOTEMPTY):
        raise
PY
    fi
    if [ "$(git -C "$SOURCE" rev-parse HEAD)" != "$REVISION" ] || [ ! -r "$SOURCE/configure" ]; then
        echo "error: $SOURCE does not contain the pinned FFmpeg source" >&2
        exit 1
    fi
fi

GAS_PREPROCESSOR_PATH="$SOURCE_DIR/gas-preprocessor.pl"




export PATH="$SOURCE_DIR:$PATH"

LIB_NAMES="libavcodec libavformat libavutil libswresample"


CONFIGURE_FLAGS="--enable-cross-compile --disable-programs \
                 --disable-armv5te --disable-armv6 --disable-armv6t2 \
                 --disable-doc --enable-pic --disable-all --disable-everything \
                 --enable-avcodec  \
                 --enable-swresample \
                 --enable-avformat \
                 --disable-xlib \
                 --enable-libopus \
                 --enable-libvpx \
                 --enable-libdav1d \
                 --enable-audiotoolbox \
                 --enable-bsf=aac_adtstoasc,vp9_superframe,h264_mp4toannexb \
                 --enable-decoder=mjpeg,mjpegb,prores,mpeg4,h264,libvpx_vp9,hevc,libopus,mp3,aac,flac,alac_at,pcm_s16le,pcm_s24le,pcm_f32le,gsm_ms_at,vorbis,libdav1d \
                 --enable-encoder=libvpx_vp9,aac_at \
                 --enable-demuxer=aac,mov,m4v,mp3,ogg,libopus,flac,wav,aiff,matroska,mpegts \
                 --enable-parser=aac,h264,mp3,libopus \
                 --enable-protocol=file \
                 --enable-muxer=mp4,matroska,mpegts \
                 --enable-hwaccel=h264_videotoolbox,hevc_videotoolbox,av1_videotoolbox \
                 "

EXTRA_CFLAGS="-DCONFIG_SAFE_BITSTREAM_READER=1"
CONFIGURE_FLAGS="$CONFIGURE_FLAGS --disable-debug"

COMPILE="y"

DEPLOYMENT_TARGET=$MACOSX_DEPLOYMENT_TARGET


if [ "$COMPILE" ]
then
	if [ ! `which yasm` ]; then
		echo 'Yasm not found'
		exit 1
	fi
	if [ ! `which pkg-config` ]; then
		echo 'pkg-config not found'
		exit 1
	else
		echo "PATH=$PATH"
		echo "pkg-config=$(which pkg-config)"
	fi
	if [ ! -x "$GAS_PREPROCESSOR_PATH" ]; then
		echo '$GAS_PREPROCESSOR_PATH not found.'
		exit 1
	fi

	if [ ! -r "$SOURCE" ]; then
		echo "FFmpeg source not found at $SOURCE"
		exit 1
	fi

	for ARCH in $ARCHS
	do
		echo "building $ARCH..."
		mkdir -p "$SCRATCH/$ARCH"
		pushd "$SCRATCH/$ARCH"
		ln -sf "$GAS_PREPROCESSOR_PATH" gas-preprocessor.pl
		ln -sf "$PKG_CONFIG" telegram-pkg-config
		if [ ! -e src ] && [ ! -L src ]; then
			ln -s "$SOURCE" src
		elif [ "$(readlink src)" != "$SOURCE" ]; then
			echo "Unexpected FFmpeg source link in $PWD/src" >&2
			exit 1
		fi

		

        CFLAGS="$EXTRA_CFLAGS -arch $ARCH"
		if [ "$ARCH" = "x86_64" ]
		then
		    PLATFORM="MacOSX"
		    CFLAGS="$CFLAGS -mmacosx-version-min=$DEPLOYMENT_TARGET"
		else
		    PLATFORM="MacOSX"
		    CFLAGS="$CFLAGS -mmacosx-version-min=$DEPLOYMENT_TARGET"
		    if [ "$ARCH" = "arm64" ]
		    then
		        EXPORT="GASPP_FIX_XCODE5=1"
		    fi
		fi

		XCRUN_SDK=`echo $PLATFORM | tr '[:upper:]' '[:lower:]'`
		CC="xcrun -sdk $XCRUN_SDK clang"

		if [ "$ARCH" = "arm64" ]
		then
		    AS="./gas-preprocessor.pl -arch aarch64 -- $CC"
		else
		    AS="./gas-preprocessor.pl -- $CC"
		fi

		CXXFLAGS="$CFLAGS"
		LDFLAGS="$CFLAGS"

		CONFIGURED_MARKER="$THIN/$ARCH/configured_marker"
		CONFIGURED_MARKER_CONTENTS=""
		if [ -r "$CONFIGURED_MARKER" ]
		then
			CONFIGURED_MARKER_CONTENTS=`cat "$CONFIGURED_MARKER"`
		fi
		if [ "$CONFIGURED_MARKER_CONTENTS" = "$CONFIGURE_FLAGS" ]
		then
			echo "1" >/dev/null
		else
			mkdir -p "$THIN/$ARCH"
			TMPDIR=${TMPDIR/%\/} ./src/configure \
			    --target-os=darwin \
			    --arch=$ARCH \
			    --cc="$CC" \
			    --as="$AS" \
			    $CONFIGURE_FLAGS \
			    --extra-cflags="$CFLAGS" \
			    --extra-ldflags="$LDFLAGS" \
			    --prefix="../../thin/$ARCH" \
			    --pkg-config=./telegram-pkg-config \
                --pkg-config-flags="--libopus_path ../../../../libopus/build/libopus --libvpx_path ../../../../libvpx/build/libvpx --libdav1d_path ../../../../dav1d/build/dav1d" \
			|| exit 1
			echo "$CONFIGURE_FLAGS" > "$CONFIGURED_MARKER"
		fi

		CORE_COUNT=`sysctl -n hw.logicalcpu`
		make -j$CORE_COUNT install $EXPORT || exit 1

		popd
	done
fi


mkdir -p "$FAT"/lib
set - $ARCHS
for LIB in "$THIN/$1/lib/"*.a
do
    LIB_NAME="$(basename "$LIB")"
    echo "LIPO_INPUT command find \"$THIN\" -name \"$LIB_NAME\""
    LIPO_INPUT=()
    while IFS= read -r -d '' path; do LIPO_INPUT+=("$path"); done < <(find "$THIN" -name "$LIB_NAME" -print0)
    lipo -create "${LIPO_INPUT[@]}" -output "$FAT/lib/$LIB_NAME" || exit 1
done
cp -rf "$THIN/$1/include" "$FAT"
