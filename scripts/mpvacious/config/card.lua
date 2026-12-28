-- mpvacious integration, 2026-12-28. GPL-3.0-or-later.
-- Installed once per Anki collection. Never replace a user's edited template.
local front = [[
<section lang="und">
  <div class="expression" dir="auto">{{Expression}}</div>
  {{#Sentence}}<div class="sentence" dir="auto">{{Sentence}}</div>{{/Sentence}}
  {{#Audio}}<div class="audio">{{Audio}}</div>{{/Audio}}
</section>]]

return {
    modelName = 'mpv · Субтитры',
    inOrderFields = {'Expression', 'Translation', 'Sentence', 'Audio', 'Image', 'Source'},
    cardTemplates = {{
        Name = 'Вспомнить перевод',
        Front = front,
        Back = [[{{FrontSide}}
<section id="answer">
  <div class="translation" dir="auto">{{Translation}}</div>
  {{#Image}}<div class="frame">{{Image}}</div>{{/Image}}
  {{#Source}}<div class="source" dir="auto">{{Source}}</div>{{/Source}}
</section>]],
    }},
    css = [[
.card {
  font: 20px/1.45 "Segoe UI", system-ui, sans-serif;
  background: #fafbf9; color: #18232a; text-align: center;
  margin: 0; padding: 28px 16px; overflow-wrap: anywhere;
}
.card.nightMode, .nightMode .card { background: #171b21; color: #f4f6f8; }
section { max-width: 32em; margin: auto; }
.expression { font-size: 1.48em; font-weight: 650; line-height: 1.25; }
.sentence, .audio { margin-top: .8em; }
.sentence b, .translation { color: #08685d; font-weight: 600; }
.nightMode .sentence b, .nightMode .translation { color: #82d8cc; }
#answer { margin-top: 1em; padding-top: 1em; border-top: 1px solid rgba(128,137,145,.4); }
.translation { font-size: 1.12em; }
.frame img { display: block; margin: 1em auto 0; max-width: 100%; max-height: 40vh; border-radius: 6px; }
.source { font-size: .8em; margin-top: .8em; opacity: .8; font-variant-numeric: tabular-nums; }
@media (max-height: 540px) {
  .card { padding: 14px; font-size: 19px; }
  .expression { font-size: 1.35em; }
  .sentence, .audio, .source { margin-top: .42em; }
  #answer { margin-top: .55em; padding-top: .55em; }
  .frame img { max-height: 35vh; margin-top: .65em; }
}
]],
}
