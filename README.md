# Executer Pro (Next-Gen Native Engine + Flutter UI)

10x faster, offline-first, multi-project video editor for **Android** and **Desktop (Windows / macOS / Linux)**.

## Finalized Architecture
- **Default 1080p @ 30fps on BOTH Phone & Desktop** (`720p` / `1080p` / `2K` / `4K` selectable; `2K/4K` on Desktop with hardware performance badges).
- **Full Export Controls**: Resolution, FPS (`24/30/60`), Bitrate (`4-80 Mbps` presets + custom), Codec (`H.264` / `H.265`).
- **Permanent Multi-Project Workspace**: Projects stay saved permanently until explicitly deleted by the user (with confirmation). Switch between half-finished videos anytime.
- **Unified Manual + AI Timeline**: 100% manual editing without AI, and full manual editing on AI-generated clips/keyframes.
- **Desktop Premiere-Style Dockable & Resizable Workspaces**: Drag panel splitters, rearrange/tab panels, and save custom workspace layouts (`workspace_layouts.json`).
- **User-Choice Proxy**: `Auto`, `Original`, `720p`, `480p` + live memory-pressure fallback.
- **External Plugins, Audio Library & Captions**: `.cube` 3D LUTs, `gl-transitions`/ISF shaders (live preview), Lottie `.json`, Desktop `OFX` & `VST3` hosts, bundled + cloud + custom Audio/SFX library, offline `whisper.cpp` captions, and `.SRT`/`.VTT`/`.ASS`/`Premiere XML`/`.otio` exchange.
- **Zero-PC Cloud Build**: Push to GitHub -> `.github/workflows/build.yml` builds Android `.apk` and Windows `.exe`.
- **In-App Android Updates**: Android releases are published as direct APKs with version metadata and can be installed from the Projects screen without removing saved projects. Sideload builds use the stable development signing key in `android_override/executer-release.jks`; it is not suitable for Google Play distribution.

## AI Edit Recipes
- Open **Edit → AI Edit** to enter an optional script, choose a video preset, view/copy the complete four-step Gemini prompt, or paste a JSON recipe directly.
- Large recipes may be pasted in ordered parts marked `// PART X/N` and `// END`. Use **+ Part N** to queue each section, then **Apply** to validate and apply the stitched JSON.
- Applying a recipe opens **Upload Needed Materials** with the exact B-Roll and music slots, their timeline ranges, and media binding actions.
