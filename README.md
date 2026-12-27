# פופקורן לאייפון

מה רואים היום, לאייפון. סרט או סדרה מתנגנים כאן, מהתוספים שמוסיפים בהגדרות; או בטלוויזיה דרך האפליקציה "שלט"; או ב-Nuvio, כגיבוי. באפליקציה עצמה אין שום מקור.

- `App/Pages` ו-`App/Resources` מועתקים מהשלט (`itamaruzan1-ai/TVRemote`) עם `tools/share.py`. משנים שם ומריצים שוב, לא כאן.
- `App/PopcornApp.swift` ו-`App/Handoff.swift` שייכים רק לאפליקציה הזאת.
- `App/Player`: התוספים, הכתוביות, הנגן (AVPlayer לקובצי MP4 ו-HLS, ‏mpv לכל השאר, דרך [MPVKit](https://github.com/mpvkit/MPVKit)) וההגדרות.
- כל דחיפה ל-`main` בונה IPA, חוץ מהודעה שיש בה `[skip ci]`.
