#!/bin/sh
# Stamp build number + short git commit into the built Info.plist
# and into a generated BuildInfo.json inside the app bundle.
#
# Ordering: this phase is last, but Xcode parallelises build work
# and ProcessInfoPlistFile is not a build phase. Without declared
# inputs the script stamped the previous build's Info.plist and
# Xcode then overwrote it, so About showed Build 1 / commit
# unknown with no warning. The project therefore declares the
# built Info.plist as an input (dependency: run after it exists)
# and BuildInfo.json in the bundle as the output. About reads
# BuildInfo.json first; Xcode never regenerates that file, so it
# cannot be overwritten after stamping.
#
# Robustness notes (the inline version silently produced
# "Build 1" with no commit on a local Xcode build):
# - Xcode run-script phases get a minimal PATH and environment, so
#   git is looked up at fixed locations, not only via PATH.
# - If no usable git binary exists (shim without a selected Xcode,
#   safe.directory refusal, ...), the commit is read directly from
#   .git/HEAD plus the loose/packed ref, which needs no git at all.
# - The built Info.plist may not exist yet when this phase runs on
#   a clean build, and TARGET_BUILD_DIR / BUILT_PRODUCTS_DIR can
#   differ; every existing candidate is stamped, and a missing
#   plist is a loud warning instead of a silent no-op.
# - plutil is preferred over PlistBuddy; both are tried.
# - CI: GITHUB_SHA / GITHUB_RUN_NUMBER win, because a shallow
#   checkout has a commit count of 1.
# Never fail the build over build info; warn instead.

set +e

SRCROOT="${SRCROOT:-$(pwd)}"
COMMIT=""
BUILD=""
SOURCE=""

short() {
    printf %s "$1" | cut -c1-8
}

# --- CI first ---------------------------------------------------
if [ -n "$GITHUB_SHA" ]; then
    COMMIT=$(short "$GITHUB_SHA")
    SOURCE="GITHUB_SHA"
fi
if [ -n "$GITHUB_RUN_NUMBER" ]; then
    BUILD="$GITHUB_RUN_NUMBER"
fi

# --- git binary -------------------------------------------------
GIT=""
for candidate in /usr/bin/git /opt/homebrew/bin/git \
                 /usr/local/bin/git "$(command -v git 2>/dev/null)"; do
    if [ -n "$candidate" ] && [ -x "$candidate" ]; then
        GIT="$candidate"
        break
    fi
done

if [ -z "$COMMIT" ] && [ -n "$GIT" ]; then
    FULL=$("$GIT" -C "$SRCROOT" rev-parse HEAD 2>/dev/null)
    if [ -n "$FULL" ]; then
        COMMIT=$(short "$FULL")
        SOURCE="git"
        COUNT=$("$GIT" -C "$SRCROOT" rev-list --count HEAD 2>/dev/null)
        case "$COUNT" in
            ''|*[!0-9]*) ;;
            *) if [ "$COUNT" -gt 1 ] && [ -z "$BUILD" ]; then
                   BUILD="$COUNT"
               fi ;;
        esac
        if [ -n "$("$GIT" -C "$SRCROOT" status --porcelain 2>/dev/null)" ]; then
            COMMIT="$COMMIT-dirty"
        fi
    fi
fi

# --- .git files, no git binary needed ---------------------------
if [ -z "$COMMIT" ]; then
    GIT_DIR="$SRCROOT/.git"
    # Worktree/submodule: .git is a file pointing at the real dir.
    if [ -f "$GIT_DIR" ]; then
        GIT_DIR=$(sed -n 's/^gitdir:[[:space:]]*//p' "$GIT_DIR" | head -n 1)
        case "$GIT_DIR" in
            /*) ;;
            *) GIT_DIR="$SRCROOT/$GIT_DIR" ;;
        esac
    fi
    HEAD_FILE="$GIT_DIR/HEAD"
    if [ -f "$HEAD_FILE" ]; then
        HEAD_VALUE=$(head -n 1 "$HEAD_FILE" | tr -d '[:space:]')
        case "$HEAD_VALUE" in
            ref:*)
                REF=${HEAD_VALUE#ref:}
                if [ -f "$GIT_DIR/$REF" ]; then
                    FULL=$(head -n 1 "$GIT_DIR/$REF" | tr -d '[:space:]')
                elif [ -f "$GIT_DIR/packed-refs" ]; then
                    FULL=$(awk -v ref="$REF" '$2 == ref {print $1; exit}' \
                           "$GIT_DIR/packed-refs")
                fi
                ;;
            *)
                FULL="$HEAD_VALUE"
                ;;
        esac
        case "$FULL" in
            [0-9a-fA-F]*)
                if [ ${#FULL} -ge 8 ]; then
                    COMMIT=$(short "$FULL")
                    SOURCE=".git/HEAD"
                fi
                ;;
        esac
    fi
fi

# --- generated BuildInfo.json in Contents/Resources -------------
# Written only after every commit source above (CI, git binary,
# .git files) had its chance, and into Contents/Resources, never
# the bundle root: unsealed files in the .app root fail code
# signing. A stale root copy from an older build is removed.
# Written even when the plist stamp fails; About prefers it.
JSON_WRITTEN=0
SEEN_JSON=""
for bundle in "$TARGET_BUILD_DIR/$FULL_PRODUCT_NAME" \
              "$BUILT_PRODUCTS_DIR/$FULL_PRODUCT_NAME"; do
    case "$bundle" in
        /*/*) ;;
        *) continue ;;
    esac
    case " $SEEN_JSON " in
        *" $bundle "*) continue ;;
    esac
    SEEN_JSON="$SEEN_JSON $bundle"
    rm -f "$bundle/BuildInfo.json" 2>/dev/null
    if mkdir -p "$bundle/Contents/Resources" 2>/dev/null && \
       printf '{"build":"%s","commit":"%s"}\n' \
           "$BUILD" "$COMMIT" > "$bundle/Contents/Resources/BuildInfo.json" 2>/dev/null; then
        JSON_WRITTEN=1
        echo "Wrote $bundle/Contents/Resources/BuildInfo.json: build=${BUILD:-unknown} commit=${COMMIT:-unknown} source=${SOURCE:-none}"
    fi
done
if [ "$JSON_WRITTEN" -eq 0 ]; then
    echo "warning: Stamp Build Info could not write Contents/Resources/BuildInfo.json into the app bundle (TARGET_BUILD_DIR=$TARGET_BUILD_DIR BUILT_PRODUCTS_DIR=$BUILT_PRODUCTS_DIR FULL_PRODUCT_NAME=$FULL_PRODUCT_NAME)"
fi

# --- stamp every candidate plist --------------------------------
stamp_plist() {
    plist="$1"
    [ -f "$plist" ] || return 1
    ok=0
    if [ -n "$COMMIT" ]; then
        if /usr/bin/plutil -replace Sticky42GitCommit \
               -string "$COMMIT" "$plist" >/dev/null 2>&1; then
            ok=1
        elif /usr/libexec/PlistBuddy \
               -c "Set :Sticky42GitCommit $COMMIT" "$plist" \
               >/dev/null 2>&1; then
            ok=1
        elif /usr/libexec/PlistBuddy \
               -c "Add :Sticky42GitCommit string $COMMIT" "$plist" \
               >/dev/null 2>&1; then
            ok=1
        fi
    fi
    if [ -n "$BUILD" ]; then
        /usr/bin/plutil -replace CFBundleVersion \
            -string "$BUILD" "$plist" >/dev/null 2>&1 || \
        /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD" \
            "$plist" >/dev/null 2>&1
    fi
    [ "$ok" -eq 1 ]
}

STAMPED=0
FOUND_PLIST=0
SEEN=""
for plist in \
    "$TARGET_BUILD_DIR/$INFOPLIST_PATH" \
    "$BUILT_PRODUCTS_DIR/$INFOPLIST_PATH" \
    "$TARGET_BUILD_DIR/$FULL_PRODUCT_NAME/Contents/Info.plist" \
    "$BUILT_PRODUCTS_DIR/$FULL_PRODUCT_NAME/Contents/Info.plist"; do
    case "$plist" in
        /*) ;;
        *) continue ;;
    esac
    case " $SEEN " in
        *" $plist "*) continue ;;
    esac
    SEEN="$SEEN $plist"
    [ -f "$plist" ] && FOUND_PLIST=1
    if stamp_plist "$plist"; then
        STAMPED=1
        echo "Stamped build info into $plist: build=${BUILD:-unchanged} commit=${COMMIT:-unknown} source=${SOURCE:-none}"
    fi
done

if [ -z "$COMMIT" ]; then
    echo "warning: Stamp Build Info found no commit (no GITHUB_SHA, no usable git, no readable .git/HEAD in $SRCROOT); About will show commit unknown"
elif [ "$STAMPED" -eq 0 ] && [ "$FOUND_PLIST" -eq 1 ] && [ "$JSON_WRITTEN" -eq 0 ]; then
    echo "warning: Stamp Build Info found commit $COMMIT and a built Info.plist, but plutil/PlistBuddy could not write it"
elif [ "$STAMPED" -eq 0 ] && [ "$JSON_WRITTEN" -eq 0 ]; then
    echo "warning: Stamp Build Info found commit $COMMIT but no built Info.plist to stamp (TARGET_BUILD_DIR=$TARGET_BUILD_DIR BUILT_PRODUCTS_DIR=$BUILT_PRODUCTS_DIR INFOPLIST_PATH=$INFOPLIST_PATH)"
fi

exit 0
