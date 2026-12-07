# Artwork sources

`account-switcher-logo.png` is the approved monochrome composition for the BroskiLabz edition: two Codex/OpenAI cards with opposing curved arrows. `app-icon-source.svg` previews the dark app tile; the Swift renderer uses macOS's continuous rounded shape.

Run `swift scripts/generate-macos-icons.swift` on macOS to regenerate `app-icon-1024.png`, `AppIcon.icns`, and the app's `menu-bar-logo.pdf`. The menu-bar PDF uses outline cards and flat arrows for template tinting and stays vector at Retina scale.

`openai-symbol.svg` is the unmodified black monoblossom SVG from [OpenAI's official 2025 logo archive](https://cdn.openai.com/brand/OpenAI-Logos-2025.zip). `openai-symbol.pdf` preserves its vector path, cropped to the symbol bounds, for Core Graphics rendering. The symbol belongs to OpenAI, is excluded from BroskiLabz's artwork ownership and the repository's MIT grant, and is subject to [OpenAI's brand terms](https://openai.com/brand/). The app is independently published by BroskiLabz and is not endorsed by OpenAI.
