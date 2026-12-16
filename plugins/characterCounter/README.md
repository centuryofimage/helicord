# CharacterCounter

Shows how long the message you're writing is, next to the buttons of the message box. It turns yellow,
orange and red on the way to the limit (`colorEffects`). The limit is 2000, or 4000 with `nitro`.

Ported from Vencord's `src/plugins/characterCounter`. Not ported: the length of the selection. A draft
from before Discord started shows no length until you type.

Uses: `composing`, `edit_message` (to see that a message was sent) and the `composer_buttons` slot.
