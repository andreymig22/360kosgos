window.STORY_TEXT = `

[meta]
title = "360-экскурсия"
projectId = student360demo
startScene = intro
lang = ru
mode = release
window = auto
autosave = false
aboutEnabled = true
aboutTitle = "О сайте и проекте"
aboutText = "Владелец сайта: федеральное государственное бюджетное образовательное учреждение высшего образования «Костромской государственный университет» (КГУ).[br][br]Адрес: 156005, Россия, Костромская область, г. Кострома, ул. Дзержинского, д. 17/11.[br]Электронная почта: [info@kosgos.ru](mailto:info@kosgos.ru).[br]Телефон: +7 (4942) 63-49-00, доб. 1010 (ректорат).[br][br][Официальный сайт КГУ](https://kosgos.ru/)[br][Политика в отношении обработки персональных данных](https://kosgos.ru/files/Svedeniya_ob_organisacii/Dokumenty/Normative%20docs/politika-kgu-v-otnoshenii-obrabotki-pdn.pdf)"
transition = fade
transitionMs = 180
bg360Quality = auto
engine.gameSandbox = strict

[bg]
introBg file=assets/backgrounds/bg-campus-hall.jpg

[scene]
# Стартуем сразу в 360-пространстве на стартовой точке main360.141,
# без мультяшной заставки (bg-campus-hall.jpg).
scene intro
goto360 main360.1s entry=default
goto after360

scene after360
bg introBg
"Экскурсия завершена."
"Теперь можно продолжить обычную часть новеллы."
`;
