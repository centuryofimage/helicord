# VcNarrator

Says who joins, leaves or moves out of the voice channel you're in, and when you mute or deafen. It
uses the system's voices: on Windows those in Settings under Speech, on Linux speech-dispatcher with
a voice such as espeak-ng, which have to be installed.

The messages can be changed, and an empty one isn't said. `{{USER}}`, `{{DISPLAY_NAME}}` and
`{{NICKNAME}}` are replaced with the person's names, or nothing if it's you. `{{CHANNEL}}` becomes "your
channel" or "another channel", since plugins don't know channels' names yet.

Ported from [Vencord's VcNarrator](https://github.com/Vendicated/Vencord/tree/main/src/plugins/vcNarrator).
