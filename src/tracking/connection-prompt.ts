export function storeConnectionPrompt(input: {
  storeName: string;
  trackingKey: string;
  hosts: string[];
  supabaseUrl: string;
  publishableKey: string;
}) {
  const hosts = input.hosts.filter(Boolean);
  const hostLine = hosts.length ? hosts.join(" או ") : "הדומיין שמחובר לכרטיס החנות";

  const url = input.supabaseUrl || "כתובת הפרויקט של Storely";
  const key = input.publishableKey || "המפתח הציבורי של Storely";

  return `חבר את האתר הזה לחנות "${input.storeName}" ב-Storely. כל הקריאות רצות בשרת, לא בדפדפן. אל תשלח store_id.

חמישה משתני סביבה ב-Production. אל תמחק את זוג ה-NEXT_PUBLIC, הקטלוג קורא לו. המעקב קורא לזוג STORELY_.
NEXT_PUBLIC_SUPABASE_URL=${url}
NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY=${key}
STORELY_SUPABASE_URL=${url}
STORELY_PUBLISHABLE_KEY=${key}
STORELY_TRACKING_KEY=${input.trackingKey}

מפתחות הסליקה נשמרים ב-Storely, לא באתר. החיוב נשלח במטבע currency שמגיע מ-storefront_shop ומ-quote_storefront: ILS, USD או EUR. באישור ההזמנה השרת קורא ל-begin_storefront_payment ומעביר את הלקוח לכתובת url שחוזרת. אחרי חזרה מדף התשלום השרת קורא קודם ל-note_storefront_payment_return ואחר כך ל-complete_storefront_payment, בשתיהן עם מחרוזת השאילתה כפי שהגיעה, בלי לסדר אותה מחדש. אם complete_storefront_payment מחזירה received: true, או שהקריאה נכשלה אחרי ש-CCode=0, הלקוח כבר חויב: מציגים "התשלום התקבל" בלי כפתור חזרה לתשלום, כי ההזמנה תטופל בממשק הניהול. גם begin_storefront_payment יכולה להחזיר received: true עם reason, ואז מציגים את reason ולא פותחים תשלום.

hostname בכל קריאה הוא ה-Host ששירת את הבקשה, בלי פרוטוקול ובלי נתיב. שלח רק אם הוא ${hostLine}.
visitor_key נשמר בעוגייה: 16 עד 80 תווים, רק אותיות, ספרות, _ ו-.
כל קריאה היא POST אל {STORELY_SUPABASE_URL}/rest/v1/rpc/{שם}
עם כותרות apikey ו-authorization Bearer של STORELY_PUBLISHABLE_KEY,
ובגוף tracking_key ו-hostname.

מוצרים, קטגוריות, משלוחים, מדיניות ופוסטים נערכים ב-CMS ונטענים באתר מ-storefront_shop. שינוי ב-CMS מופיע באתר בטעינה הבאה. האתר לא כותב מוצרים בעצמו.
storefront_shop לא מחזיר סקשנים של עמוד הבית, הדר או פוטר. הפריסה הזו היא קוד של האתר. באנר, סדר סקשנים או סקשן חדש דורשים Deploy של האתר, לא שמירה ב-CMS.
כל מוצר מגיע עם tracked ו-stock. tracked=false אומר שאין מעקב מלאי, והמוצר תמיד ניתן לרכישה. tracked=true ו-stock=0 אומר שהמוצר אזל: הציגו «אזל מהמלאי» על כרטיס המוצר ובעמוד המוצר, בלי כפתור הוספה לסל. אי אפשר להוסיף לעגלה מוצר שאזל, ואי אפשר לבחור כמות גדולה מה-stock. אותם שדות קיימים גם על כל וריאנט.
למוצר יכולות להיות אפשרויות. options, וגם merch.options, הוא מערך של name ו-values, עד 3 אפשרויות, למשל צבע ומידה. אפשרות צבע יכולה לכלול colors, מפה משם הגוון לצבע hex כמו #b42318. עיגול הצבע באתר משתמש בצבע הזה. כל וריאנט כולל selected, מפה משם האפשרות לערך, וגם title, price, stock ו-tracked. וריאנט יכול לכלול image, כתובת https של התמונה שלו. בעמוד המוצר הציגו בחירה נפרדת לכל אפשרות. צבע מוצג כעיגול צבע, ומידה או כל אפשרות אחרת ככפתור. השילוב הנבחר קובע את הוריאנט, את המחיר ואת המלאי. שילוב שאזל מסומן ולא נכנס לסל. כשלוריאנט הנבחר יש image, התמונה הראשית של המוצר מתחלפת לתמונה הזו. בלי image נשארת התמונה הראשית של המוצר.
policies.items הוא מערך המסמכים: id, title, body כ-HTML, footer כ-boolean, ו-cart ו-checkout עם הערכים hidden, link או checkbox.
בפוטר הציגו קישור לכל מסמך עם footer=true. הקישור נפתח בעמוד /policies/{id} ומציג את title ואת body.
בעגלת הקניות הציגו לפי cart, ובדף התשלום לפי checkout: hidden לא מוצג, link הוא קישור, checkbox הוא תיבת סימון "קראתי ואני מסכים" עם קישור לאותו עמוד. אי אפשר להמשיך לתשלום בלי לסמן כל תיבת סימון שמופיעה בעגלה או בדף התשלום.
אם policies.items חסר, התייחסו לשדות return, privacy, terms, shipping, contact, legal ו-purchase כ-HTML של מסמכים מובנים, עם קישור בפוטר ובדף התשלום.
הנחה שסומנה ב-CMS כ"מוצגת באתר" מגיעה על המוצר. sale (או null) הוא מבצע אוטומטי: price הוא המחיר אחרי ההנחה, was המחיר המקורי, badge טקסט התגית, endsOn תאריך הסיום, variants מפה ממזהה וריאנט למחיר, ו-bundles מערך qty ו-price של מארזי הכמות. כשיש sale, זה המחיר של המוצר בכל מקום: בכרטיס, בעמוד המוצר, במארזים ובעגלה. הציגו את was מחוק ואת badge כתגית. quote_storefront כבר מחשב את העגלה במחירי sale, וה-discount שחוזר הוא רק מה שיורד מעבר להם.
codeOffer (או null) הוא קוד קופון שמוצג באתר: code, badge, price ו-variants ו-bundles באותו מבנה. הציגו את badge כתגית ואת price כ"מחיר עם הקוד". המחיר הרגיל לא משתנה עד שהלקוח מזין את הקוד בקופה.
השדה currency ב-storefront_shop וב-quote_storefront הוא מטבע החנות: ILS, USD או EUR. הציגו את הסמל המתאים בכל מחיר בחנות ובסל.

אירועים נערכים ב-CMS תחת תוכן / אירועים. האתר קורא ל-store_public_events עם target_store, כמו store_public_catalog, בלי tracking_key. הקריאה רצה בשרת עם המפתח הציבורי. התשובה היא מערך. אם החנות לא פעילה או שאין אירוע לפרסום, חוזר []. טיוטה לא חוזרת, וקישור זום לא חוזר אף פעם.
כל אירוע: slug, title, short, body כמערך פסקאות בלי HTML, date בפורמט YYYY-MM-DD, from ו-to בפורמט HH:MM לפי שעון ישראל, online, address (null באירוע אונליין), price כמספר שלם (0 הוא חינם), status ו-image ככתובת https או null. status הוא open, full, ended או cancelled. המיון הוא date ואחר כך from. עמוד האירוע הוא /events/{slug}.
הרשמה קוראת ל-register_store_event עם target_store, event_slug, full_name, phone, email, stage, due_date, pregnancy_week, baby_birth_date, terms_accepted ו-marketing_consent. stage הוא pregnant או gave_birth. בהריון שולחים due_date או pregnancy_week בין 4 ל-42, ובלי תאריך לידה של תינוק. אחרי לידה שולחים baby_birth_date, ובלי תאריך משוער ובלי שבוע. תאריך חסר נשלח כ-null, לא כמחרוזת ריקה. terms_accepted חייב להיות true.
באירוע חינמי במצב open ההרשמה נסגרת מיד, וה-CMS שולח מייל אישור. באירוע בתשלום התשובה היא pending=true עם registrationId ו-price. גובים באותה סליקה של החנות. החשבונית נשארת אצל חברת הסליקה. רק אחרי שהתשלום הצליח השרת קורא ל-confirm_store_event_payment עם target_store ו-registration_id. אז נוצרת הזמנה ב-CMS והמייל יוצא מכתובת החנות. במייל של אירוע אונליין יש את קישור הזום, ובאירוע פרונטלי את הכתובת. תזכורת במייל יוצאת יום לפני ושעה לפני. אם לחנות יש SMS, אותן שתי תזכורות יוצאות גם ב-SMS.

פופאפים נערכים ב-CMS תחת שיווק / פופאפים. storefront_shop מחזיר popups: רק פעילים שבתוך חלון startsAt ו-endsAt, עד 20, מהחדש לישן. כל פריט הוא id, design ו-targeting.
הציגו פופאפ אחד בכל טעינת עמוד: הראשון שהעמוד, המכשיר והתדירות שלו מתקיימים.
targeting.pages: all, home, product, catalog, checkout, content כ-boolean, ו-paths כקידומות שמתחילות ב-/. home הוא /, product הוא /product, catalog הוא /products או /olimini, checkout הוא /checkout, content הוא מאמר (כולל הנתיב בעברית, /articles ו-/journal) או /podcast. נתיב /articles/{slug} תופס גם את /journal/{slug} ואת כתובת המאמר בעברית. קידומת אחרת תופסת את הנתיב עצמו וכל מה שמתחתיו.
targeting.trigger הוא immediate, delay, scroll או exit. delaySeconds ו-scrollPercent הם המספרים. exit במחשב הוא יציאת העכבר מהקצה העליון, ובנייד אותה השהיה כמו delaySeconds. אם העמוד קצר מדי לגלילה, scroll נופל להשהיה.
targeting.frequency הוא always, session, day או once. סגירה או שליחה נשמרות ב-localStorage תחת storely-popup:{id}, ו-session ב-sessionStorage. always חוזר רק אחרי מעבר עמוד.
targeting.device הוא all, desktop או mobile. desktop הוא רוחב מעל 760.
design.layout הוא modal, bar או corner. design.blocks שהאתר מציג: heading, text, image, logo, button, field, spacer, row ו-overlay. row מחזיק עמודות של הבלוקים האלה. overlay מציג אותם מעל תמונה אחת. בלוק מסוג אחר לא מוצג, ופופאפ שכל הבלוקים שלו כאלה לא מופיע. טקסט מוצג כטקסט, לא כ-HTML. style שנקרא: color, fontFamily (inherit, heebo, frank, playfair), fontWeight, fontSize, letterSpacing, align, ובכפתור גם background, radius ו-width. בתמונה: fit, radius, width, frame, bleed, fade, fadeSide, focus. ב-overlay: height, fit, padding, gap, align, justify. מפתח style אחר לא משנה את האתר. תמונה וקישור רק ב-https, או נתיב שמתחיל ב-/ יחיד. mailto ו-tel מותרים לכפתור. style.fit הוא contain או cover.
אם יש field, זה טופס. fieldType consent הוא תיבת הסכמה לדיוור. השליחה רצה בשרת אל submit_store_popup_lead עם tracking_key, hostname, popup_id, fields ו-page_path. fields הוא אובייקט מחרוזות. הסכמה נשלחת כ-yes רק אחרי סימון מפורש. בלי הסכמה נדרשת ההרשמה נדחית ולא נרשמת הסכמת דיוור. כתובת שכבר נרשמה לאותו פופאפ נדחית. אחרי הצלחה הציגו successTitle ו-successText. אם חזר coupon, הציגו אותו עם כפתור העתקה. אל תשלחו דיוור בלי הסכמה שמורה.
שאלון 5% נערך ב-CMS תחת שיווק / פופאפים, בכותרת שאלון. storefront_shop מחזיר quiz רק כשהשאלון פעיל, ואחרת quiz הוא null ונשאר השאלון הקבוע באתר. quiz כולל את טקסטי הפתיחה, התמונה, הטופס ומסך הסיום, ואת entry ו-questions. כל question הוא id, title ו-choices. כל choice הוא id, label, next ו-products. next הוא id של שאלה אחרת, או form כשנגמרות השאלות ונפתח טופס הפרטים. products הם מזהי המוצרים שמוצגים אחרי התשובה שהובילה לטופס. מתחילים ב-entry. טקסט מוצג כטקסט, לא כ-HTML. תמונה רק ב-https.
אחרי שהאישה שולחת את טופס הפרטים, השרת קורא ל-submit_store_quiz עם tracking_key, hostname, email, person_name, phone, answers ו-marketing_consent. answers הוא מערך של questionId ו-choiceId, רק שאלות שהיא באמת ענתה, לפי ה-id מהשאלון. אותה כתובת שנשלחת שוב מעדכנת את התשובות. בטופס יש תיבת אישור שלא מסומנת מראש, וההטבה ניתנת גם בלי לסמן אותה. marketing_consent הוא true רק אם סימנה את התיבה, ו-sms_consent הוא true רק אם התיבה מזכירה SMS והיא סימנה אותה. details הוא אובייקט עם products, רשימה של עד 4 מוצרים עם title ו-path של עמוד המוצר שמתחיל ב-/, עם answers, רשימה של question ו-answer בטקסט כפי שהוצגו, ועם pregnancyWeek אם נבחר. מזה נבנים המשתנים {quiz_product}, {quiz_product_url}, {quiz_products} ו-{quiz_answers} במיילים וב-SMS. בלי אימייל תקין לא שומרים. הקריאה רצה בשרת עם המפתח הציבורי, כמו שאר קריאות החנות.
אל תפתחו פופאפ כשתפריט, חיפוש, חשבון או סל פתוחים. סוגרים ברקע אם closeOnOverlay, ב-Escape ובכפתור. modal נועל גלילה. כבדו prefers-reduced-motion.
design.overlay הוא אחוז הכהיה מ-0 עד 80, לא אטימות בין 0 ל-1. 46 הוא הרקע הרגיל, קצת שקוף. ב-modal הרקע מאחורי הכרטיס הוא rgba(20,16,14, overlay/100). אם המספר גדול מ-1 מחלקים אותו ב-100. אסור רקע שחור אטום, והאתר נשאר נראה מאחורי ההכהיה.

קופון נוצר ב-CMS. בסל קוראים ל-quote_storefront עם lines, code, shipping_name, customer_email ו-gift_code. המחיר, ההנחה, המשלוח והמטבע מגיעים מהתשובה. משלוח חינם אוטומטי מצטרף לכל קופון, והמינימום שלו נבדק על הסכום אחרי ההנחה. freeShipping=true אומר שכל אפשרויות המשלוח חינם. אחרי שהתשובה הגיעה, הציגו משלוח חינם לפי freeShipping ולא לפי חישוב באתר.
כל שורה ב-lines היא variantId ו-quantity. אם הלקוח בחר באנדל, מארז כמות של אותו מוצר, הוסיפו לשורה bundle: true ו-bundleQty עם מספר היחידות במארז. quantity נשאר מספר הבקבוקים. בלי זה הקופה מחייבת כל בקבוק במחיר המלא, והשילוב "משתלבת עם באנדלים" לא יכול לחול.
אם התשובה מכילה addGift=true, הוסיפו לעגלה את giftVariantId בכמות giftQuantity, ואז קראו שוב ל-quote_storefront לפני שמציגים את הסכום. בלי זה קוד של מוצר תמורת מוצר נראה פעיל, אבל המוצר במתנה לא נכנס לסל וההנחה נשארת 0. אחרי שהמתנה בעגלה, discount הוא מחיר המתנה. אם bundleBlocked=true, הקוד לא חל כי המוצר הנדרש נקנה בבאנדל וההנחה לא מסומנת כמשתלבת עם באנדלים.

עגלה שננטשה נשמרת ב-save_storefront_checkout עם visitor_key, lines ופרטי הלקוח.

begin_storefront_payment מקבל את אותם שדות של העגלה והלקוח, וגם customer_note עם הערות המשלוח, pregnancy_week, baby_birth, heard, heard_detail ו-marketing_consent. complete_storefront_payment יוצר את ההזמנה, הלקוח, המלאי והקופון רק אחרי שחברת הסליקה אישרה. ההערות והפרטים האלה נשמרים על ההזמנה, מופיעים בממשק הניהול, ונשלחים במייל אישור ללקוחה ובמייל למנהל.

צפייה חיה, ניתוח ולוח הבקרה מגיעים מ-record_storefront_event:
page_view בכל עמוד,
add_to_cart כשמוצר נוסף לסל,
begin_checkout במעבר לתשלום,
purchase אחרי place_storefront_order, עם amount של סכום ההזמנה.
אם עיר או מדינה ידועות, שלח אותן ב-page_view.
ב-page_view שלח גם referrer (ה-Host של document.referrer), utm_source, utm_medium ו-utm_campaign מהכתובת שנחתה. אם אין ערך, שלח מחרוזת ריקה. מזה מגיע מסך הייחוס.

פיקסלים ותגים נערכים ב-CMS תחת שיווק / אינטגרציות. storefront_shop מחזיר tracking עם meta ו-google. כל אחד מהם יכול להיות null, ואז לא טוענים אותו.
tracking.meta הוא pixelId, events מתוך PageView, ViewContent, AddToCart, InitiateCheckout ו-Purchase, ו-currency. טענו את fbevents.js, קראו ל-fbq init עם pixelId, ושלחו רק אירוע שמופיע ב-events, עם eventID ייחודי. את אותו אירוע, עם אותו event_id, השרת שולח ל-record_meta_event עם tracking_key, hostname, event_name, event_id, event_source_url, client_ip, user_agent, fbp ו-fbc מהעוגיות _fbp ו-_fbc, ו-value ו-content_ids כשיש. אסימון הגישה נשאר ב-Storely.
tracking.google הוא gtm, ga4, gads, code ו-currency. gtm הוא מזהה GTM-: דחפו ל-dataLayer את {"gtm.start": Date.now(), event: "gtm.js"} וטענו את https://www.googletagmanager.com/gtm.js?id={gtm}. ga4 הוא id ו-events מתוך page_view, view_item, add_to_cart, begin_checkout ו-purchase. gads הוא מזהה AW-. אם יש ga4 או gads, טענו את https://www.googletagmanager.com/gtag/js?id={המזהה הראשון}, הגדירו gtag שדוחף את arguments ל-dataLayer, וקראו ל-gtag("config") לכל מזהה. ב-ga4 העבירו send_page_view: false, ושלחו page_view בעצמכם בכל מעבר עמוד.
אירועי המסחר של Google נשלחים מאותן נקודות כמו של Meta: view_item בעמוד מוצר, add_to_cart בהוספה לסל, begin_checkout במעבר לתשלום ו-purchase אחרי שהתשלום אושר, עם currency, value, items (item_id ו-quantity) וב-purchase גם transaction_id. ל-GA4 שולחים רק אירוע שמופיע ב-ga4.events. כשיש gtm, דחפו כל אירוע גם ל-dataLayer בפורמט {event, ecommerce}, ולפני כל אירוע מסחר דחפו {ecommerce: null}.
code הוא head ו-body, HTML שהחנות הדביקה. הוסיפו אותו פעם אחת בטעינה הראשונה, ל-head ול-body. תגית script שנכנסת דרך innerHTML לא רצה, לכן בנו כל script מחדש עם createElement והעתיקו את המאפיינים והתוכן.`;
}
