# Transcriber 1.0

First public release.

Transcriber turns audio and video files, and what you record, into text and tells the speakers apart. Transcription, speaker separation and search run on your Mac. Your recordings and transcripts stay on it unless you turn on an external analysis service, which asks first and names where it sends them.

**Requirements:** a Mac with Apple silicon and macOS 14 or later. Summaries, meeting notes and questions with the macOS model need macOS 26 with Apple Intelligence turned on.

## What it does

- Transcribes 25 European languages with Parakeet TDT 0.6B v3, with punctuation and a timestamp for every word, and separates the speakers with pyannote community-1. A voice library recognizes the same person from one file to the next.
- Imports by drag and drop, whole folders, a watched folder, the Finder service, Shortcuts actions and web addresses (through yt-dlp, which Transcriber installs when you ask). MKV, WebM, AVI, WMV, FLV and OGG files are read with the bundled FFmpeg.
- Records the microphone, the system audio or both on separate channels, with live text, a menu bar mode, and optional automatic recording of calls (macOS 14.2 or later).
- Lets you correct the transcript without losing its timestamps: synced playback, find and replace, bookmarks, chapters, a review mode for uncertain passages, undo and redo. Reprocessing asks before replacing your corrections, and More ▸ Restore Previous Version brings them back.
- Searches by words and by meaning, and organizes recordings in folders and tags.
- Writes summaries, meeting notes and title suggestions, translates, and answers questions about a recording, with the macOS model or, if you choose, Ollama, an Anthropic or OpenAI API key, Claude Code or Codex CLI.
- Exports TXT, Markdown, JSON, SRT, VTT, CSV, TSV, RTTM, DOCX, PDF, Final Cut Pro XML and Premiere markers, or your own templates.
- Comes with the `transcriber` command and an MCP server for local agents: Transcriber ▸ Install Command Line Tool.
- Speaks English, French, Spanish, German, Italian, Brazilian Portuguese, Dutch, Japanese and Simplified Chinese.

## First launch

The welcome window lists the two models Transcriber needs (about 505 MB) and downloads them from Hugging Face after you agree. If an earlier version left models in the FluidAudio folder, it can check and copy them instead.

## Reporting a problem

Help ▸ Report a Problem… opens a pre-filled form at https://github.com/charlie404/transcriber-releases/issues/new. Help ▸ Export Diagnostic Log… writes a log you can attach; it contains no transcript.
