import { blankBlock, type EmailBlock, type Flow, type FlowStep, type MarketingEmail, type MarketingSms } from "@/data/mock/marketing-session";

export type RecipeKey = "cart" | "welcome" | "review" | "shipped" | "winback" | "due" | "newborn";

export type RecipeOptions = { color: string; code: string };

export type RecipeBundle = {
  flow: Pick<Flow, "name" | "trigger" | "lookback" | "steps">;
  emails: MarketingEmail[];
  sms: MarketingSms[];
};

export type Recipe = {
  key: RecipeKey;
  name: string;
  detail: string;
  channels: Array<"email" | "sms">;
  usesCode: boolean;
  baby?: boolean;
  outline: string[];
  build: (options: RecipeOptions) => RecipeBundle;
};

function inkOn(color: string) {
  const hex = /^#[0-9a-fA-F]{6}$/.test(color) ? color.slice(1) : "1a1a1a";
  const [r, g, b] = [0, 2, 4].map((at) => parseInt(hex.slice(at, at + 2), 16) / 255);
  const light = 0.2126 * r + 0.7152 * g + 0.0722 * b;
  return light > 0.6 ? "#1a1a1a" : "#ffffff";
}

function paint(color: string) {
  return /^#[0-9a-fA-F]{6}$/.test(color) ? color : "#1a1a1a";
}

const kit = (color: string) => {
  const brand = paint(color);
  return {
    logo: (): EmailBlock => blankBlock("logo"),
    gap: (size: "s" | "m" | "l" = "m"): EmailBlock => ({ ...blankBlock("spacer"), size } as EmailBlock),
    line: (): EmailBlock => ({ ...blankBlock("divider"), color: "#ececec" } as EmailBlock),
    title: (text: string): EmailBlock => ({ ...blankBlock("heading"), text, align: "center", color: brand, size: 28 } as EmailBlock),
    subtitle: (text: string): EmailBlock => ({ ...blankBlock("heading"), text, align: "center", color: "#1a1a1a", size: 18 } as EmailBlock),
    body: (text: string): EmailBlock => ({ ...blankBlock("text"), text, align: "center", color: "#3d3d3d", size: 16 } as EmailBlock),
    note: (text: string): EmailBlock => ({ ...blankBlock("text"), text, align: "center", color: "#7a7a7a", size: 12 } as EmailBlock),
    button: (label: string, href: string): EmailBlock => ({ ...blankBlock("button"), label, href, align: "center", color: brand, textColor: inkOn(brand), size: 16, weight: 700 } as EmailBlock),
    code: (code: string, line: string): EmailBlock[] => code ? [
      ({ ...blankBlock("divider"), color: "#ececec" } as EmailBlock),
      ({ ...blankBlock("text"), text: line, align: "center", color: "#3d3d3d", size: 14 } as EmailBlock),
      ({ ...blankBlock("heading"), text: code, align: "center", color: brand, size: 36 } as EmailBlock),
      ({ ...blankBlock("divider"), color: "#ececec" } as EmailBlock),
    ] : [],
  };
};

function mail(name: string, subject: string, preview: string, blocks: EmailBlock[]): MarketingEmail {
  return { id: crypto.randomUUID(), name, subject, preview, blocks };
}

function text(name: string, body: string): MarketingSms {
  return { id: crypto.randomUUID(), name, text: body };
}

const send = (email: MarketingEmail): FlowStep => ({ type: "email", emailId: email.id });
const sendSms = (message: MarketingSms): FlowStep => ({ type: "sms", smsId: message.id });
const wait = (value: number, unit: "שעות" | "ימים"): FlowStep => ({ type: "wait", value: String(value), unit });
const when = (field: string, value: "yes" | "no", yes: FlowStep[], no: FlowStep[] = []): FlowStep => ({ type: "cond", match: "all", rules: [{ field, op: "is", value }], yes, no });

export const RECIPES: Recipe[] = [
  {
    key: "cart",
    name: "עגלה נטושה",
    detail: "מחזירה לקוחות שהשאירו מוצרים בעגלה. האוטומציה שמכניסה הכי הרבה כסף.",
    channels: ["email", "sms"],
    usesCode: true,
    outline: ["שעה אחרי שהעגלה ננטשה: מייל עם המוצרים שבעגלה", "יום אחרי, אם העגלה עדיין פתוחה: מייל ו-SMS עם קוד ההטבה", "מי שקנה בדרך יוצא מהאוטומציה לבד"],
    build: ({ color, code }) => {
      const ui = kit(color);
      const first = mail("עגלה נטושה · תזכורת", "שכחתם משהו בעגלה?", "המוצרים שבחרתם עדיין שמורים", [
        ui.logo(), ui.gap("s"),
        ui.title("שכחתם משהו?"),
        ui.body("היי {first_name}, שמרנו לכם את העגלה. הנה מה שבחרתם:"),
        ui.body("{cart_items}"),
        ui.subtitle("סה״כ {cart_total}"),
        ui.gap("s"),
        ui.button("להשלמת ההזמנה", "{checkout_url}"),
        ui.gap(), ui.note("שאלה לפני שמזמינים? פשוט עונים למייל הזה."),
      ]);
      const second = mail("עגלה נטושה · הטבה", code ? `שמרנו לכם הטבה על העגלה` : "העגלה שלכם עדיין מחכה", code ? `קוד ${code} מחכה לכם` : "המוצרים עדיין שמורים", [
        ui.logo(), ui.gap("s"),
        ui.title("העגלה עדיין מחכה"),
        ui.body(code ? "היי {first_name}, רצינו לעזור לכם להחליט. הנה הטבה לעגלה שלכם:" : "היי {first_name}, המוצרים שבחרתם עדיין שמורים, אבל לא לנצח."),
        ...ui.code(code, "קוד ההטבה שלכם"),
        ui.body("{cart_items}"),
        ui.gap("s"),
        ui.button("חזרה לעגלה", "{checkout_url}"),
      ]);
      const reminder = text("עגלה נטושה · SMS", code
        ? "היי {first_name}, העגלה שלך ב-{store_name} עדיין שמורה. עם הקוד " + code + " יש לך הטבה: {checkout_url}"
        : "היי {first_name}, העגלה שלך ב-{store_name} עדיין שמורה: {checkout_url}");
      return {
        emails: [first, second],
        sms: [reminder],
        flow: {
          name: "עגלה נטושה",
          trigger: "הלקוח נטש עגלה",
          steps: [wait(1, "שעות"), send(first), wait(23, "שעות"), when("in_cart", "yes", [{ type: "both", mail: [send(second)], phone: [sendSms(reminder)] }])],
        },
      };
    },
  },
  {
    key: "welcome",
    name: "ברוכים הבאים",
    detail: "מי שנרשם לדיוור מקבל היכרות וקוד הטבה. מי שענה על השאלון מקבל את ההמלצה האישית שלו.",
    channels: ["email"],
    usesCode: true,
    outline: ["מיד בהרשמה: מי שענה על השאלון מקבל מייל עם המוצר שהומלץ לו, ושאר הנרשמים מקבלים מייל היכרות", "אחרי 3 ימים, אם עוד לא קנה: תזכורת עם קוד ההטבה"],
    build: ({ color, code }) => {
      const ui = kit(color);
      const quiz = mail("ברוכים הבאים · מהשאלון", "ההמלצה האישית שלכם מוכנה", "לפי התשובות שלכם בשאלון", [
        ui.logo(), ui.gap("s"),
        ui.title("ההמלצה שלכם, {first_name}"),
        ui.body("לפי התשובות שלכם בשאלון, זה מה שהכי מתאים לכם עכשיו:"),
        ui.subtitle("{quiz_product}"),
        ui.gap("s"),
        ui.button("לצפייה במוצר", "{quiz_product_url}"),
        ...ui.code(code, "ובשביל ההזמנה הראשונה, קוד ההטבה שלכם:"),
        ui.gap(), ui.note("קיבלתם את המייל כי נרשמתם לעדכונים מ-{store_name}."),
      ]);
      const hello = mail("ברוכים הבאים · היכרות", "ברוכים הבאים ל-{store_name}", code ? `מתנה קטנה להזמנה הראשונה` : "כיף שהצטרפתם", [
        ui.logo(), ui.gap("s"),
        ui.title("ברוכים הבאים, {first_name}"),
        ui.body("כיף שהצטרפתם אל {store_name}. מעכשיו תהיו הראשונים לשמוע על מוצרים חדשים, מבצעים וטיפים."),
        ...ui.code(code, "מתנה קטנה להזמנה הראשונה:"),
        ui.gap("s"),
        ui.button("לחנות", "{store_url}"),
        ui.gap(), ui.note("קיבלתם את המייל כי נרשמתם לעדכונים מ-{store_name}."),
      ]);
      const nudge = mail("ברוכים הבאים · תזכורת", code ? `הקוד ${code} עדיין מחכה לכם` : "הצצה למה שהלקוחות שלנו אוהבים", code ? "ההטבה להזמנה הראשונה עדיין בתוקף" : "כמה דברים שכדאי להכיר", [
        ui.logo(), ui.gap("s"),
        ui.title(code ? "לא שכחנו אתכם" : "הכירו אותנו קצת יותר"),
        ui.body(code ? "היי {first_name}, רק מזכירים שההטבה להזמנה הראשונה עדיין מחכה לכם." : "היי {first_name}, רצינו לספר קצת על מה שאנחנו עושים ועל המוצרים שהלקוחות הכי אוהבים."),
        ...ui.code(code, "הקוד שלכם:"),
        ui.gap("s"),
        ui.button(code ? "לבחירת מוצר" : "לחנות", "{store_url}"),
      ]);
      return {
        emails: [quiz, hello, nudge],
        sms: [],
        flow: {
          name: "ברוכים הבאים",
          trigger: "לקוח נרשם לדיוור",
          steps: [when("quiz", "yes", [send(quiz)], [send(hello)]), wait(3, "ימים"), when("paid", "no", [send(nudge)])],
        },
      };
    },
  },
  {
    key: "review",
    name: "בקשת ביקורת",
    detail: "שבועיים אחרי רכישה מבקשים חוות דעת. מייל אישור ההזמנה כבר יוצא לבד ולא נכלל כאן.",
    channels: ["email"],
    usesCode: true,
    outline: ["14 ימים אחרי שההזמנה שולמה: מייל שמבקש ביקורת, ואם יש קוד, הטבה לקנייה הבאה"],
    build: ({ color, code }) => {
      const ui = kit(color);
      const ask = mail("בקשת ביקורת", "איך היה, {first_name}?", "נשמח לשמוע מה דעתכם", [
        ui.logo(), ui.gap("s"),
        ui.title("איך היה?"),
        ui.body("היי {first_name}, עברו כמה ימים מאז שההזמנה הגיעה. נשמח לשמוע מה דעתכם. ביקורת קצרה עוזרת ללקוחות אחרים לבחור, ועוזרת לנו להשתפר."),
        ui.gap("s"),
        ui.button("לכתיבת ביקורת", "{store_url}"),
        ...ui.code(code, "תודה מראש. הנה הטבה לקנייה הבאה:"),
        ui.gap(), ui.note("משהו לא היה בסדר? עונים למייל הזה ונטפל בזה אישית."),
      ]);
      return { emails: [ask], sms: [], flow: { name: "בקשת ביקורת", trigger: "הזמנה שולמה", steps: [wait(14, "ימים"), send(ask)] } };
    },
  },
  {
    key: "shipped",
    name: "ההזמנה בדרך",
    detail: "כשמסמנים הזמנה כסופקה, הלקוח מקבל מייל ו-SMS שהחבילה יצאה.",
    channels: ["email", "sms"],
    usesCode: false,
    outline: ["כשההזמנה מסומנת כסופקה: מייל ו-SMS שההזמנה יצאה לדרך"],
    build: ({ color }) => {
      const ui = kit(color);
      const shipped = mail("ההזמנה בדרך", "ההזמנה שלכם יצאה לדרך", "עוד מעט היא אצלכם", [
        ui.logo(), ui.gap("s"),
        ui.title("ההזמנה בדרך אליכם"),
        ui.body("היי {first_name}, ארזנו את ההזמנה באהבה והיא כבר יצאה לדרך."),
        ui.body("{cart_items}"),
        ui.gap("s"),
        ui.button("לפרטי ההזמנה", "{account_url}"),
        ui.gap(), ui.note("שאלה על המשלוח? עונים למייל הזה."),
      ]);
      const message = text("ההזמנה בדרך · SMS", "היי {first_name}, ההזמנה שלך מ-{store_name} יצאה לדרך! פרטים באזור האישי: {account_url}");
      return {
        emails: [shipped],
        sms: [message],
        flow: { name: "ההזמנה בדרך", trigger: "הזמנה סופקה", steps: [{ type: "both", mail: [send(shipped)], phone: [sendSms(message)] }] },
      };
    },
  },
  {
    key: "winback",
    name: "החזרת לקוחות",
    detail: "לקוח שלא קנה חודשיים מקבל מייל עם הטבה, ואם לא חזר, גם SMS.",
    channels: ["email", "sms"],
    usesCode: true,
    outline: ["60 יום אחרי הרכישה האחרונה: מייל «התגעגענו» עם קוד ההטבה", "4 ימים אחרי, אם עוד לא קנה: SMS קצר"],
    build: ({ color, code }) => {
      const ui = kit(color);
      const miss = mail("החזרת לקוחות · התגעגענו", "התגעגענו, {first_name}", code ? "הכנו לכם הטבה לחזרה" : "יש חדש בחנות", [
        ui.logo(), ui.gap("s"),
        ui.title("התגעגענו"),
        ui.body("היי {first_name}, עבר קצת זמן מאז הביקור האחרון שלכם. יש אצלנו לא מעט חדש, ורצינו שתהיו הראשונים לראות."),
        ...ui.code(code, "ובשביל החזרה, הטבה רק בשבילכם:"),
        ui.gap("s"),
        ui.button("לחנות", "{store_url}"),
      ]);
      const ping = text("החזרת לקוחות · SMS", code
        ? "היי {first_name}, מחכה לך הטבה ב-{store_name} עם הקוד " + code + ": {store_url}"
        : "היי {first_name}, יש חדש ב-{store_name}. בואו לראות: {store_url}");
      return {
        emails: [miss],
        sms: [ping],
        flow: { name: "החזרת לקוחות", trigger: "לא קנה X ימים", lookback: 60, steps: [send(miss), wait(4, "ימים"), when("paid", "no", [sendSms(ping)])] },
      };
    },
  },
  {
    key: "due",
    name: "לקראת הלידה",
    detail: "בשבוע 32 הלקוחה מקבלת מייל הכנה ללידה עם המוצרים שכדאי שיהיו מוכנים.",
    channels: ["email", "sms"],
    usesCode: true,
    baby: true,
    outline: ["כשהלקוחה מגיעה לשבוע 32: מייל «מתכוננות ללידה» עם קישור לחנות", "3 ימים אחרי, אם עוד לא קנתה: SMS קצר עם הקוד"],
    build: ({ color, code }) => {
      const ui = kit(color);
      const ready = mail("לקראת הלידה · שבוע 32", "שבוע {pregnancy_week}, {first_name}! מתכוננות ללידה", "מה כדאי שיהיה מוכן בבית", [
        ui.logo(), ui.gap("s"),
        ui.title("שבוע {pregnancy_week}, הישורת האחרונה"),
        ui.body("היי {first_name}, עוד כמה שבועות והתינוק כבר כאן. זה בדיוק הזמן להכין את מה שתצטרכי בימים הראשונים אחרי הלידה, כדי שלא תצטרכי לחשוב על זה אחר כך."),
        ...ui.code(code, "הטבה להכנות שלך:"),
        ui.gap("s"),
        ui.button("למוצרים להתאוששות אחרי לידה", "{store_url}"),
        ui.gap(), ui.note("קיבלת את המייל כי נרשמת לעדכונים מ-{store_name}."),
      ]);
      const ping = text("לקראת הלידה · SMS", code
        ? "היי {first_name}, שבוע {pregnancy_week}! מתכוננות ללידה? עם הקוד " + code + " יש לך הטבה: {store_url}"
        : "היי {first_name}, שבוע {pregnancy_week}! כל מה שצריך לימים שאחרי הלידה: {store_url}");
      return {
        emails: [ready],
        sms: [ping],
        flow: { name: "לקראת הלידה", trigger: "הגיעה לשבוע הריון", lookback: 32, steps: [send(ready), wait(3, "ימים"), when("paid", "no", [sendSms(ping)])] },
      };
    },
  },
  {
    key: "newborn",
    name: "אחרי הלידה",
    detail: "שבועיים אחרי הלידה מזל טוב ומה עוזר בהתאוששות, ואחרי 3 חודשים עוד מייל.",
    channels: ["email"],
    usesCode: true,
    baby: true,
    outline: ["שבועיים אחרי הלידה: מייל מזל טוב עם מוצרים להתאוששות", "חודש וחצי אחרי, אם לא קנתה מאז: מייל המשך עם הקוד"],
    build: ({ color, code }) => {
      const ui = kit(color);
      const hello = mail("אחרי הלידה · מזל טוב", "מזל טוב, {first_name}!", "כמה מילים לשבועות הראשונים", [
        ui.logo(), ui.gap("s"),
        ui.title("מזל טוב!"),
        ui.body("היי {first_name}, עברו {baby_age} מאז הלידה. מקווים שאת והתינוק מרגישים טוב. בשבועות האלה הגוף עוד מתאושש, ומגיע לך שיהיה לך קל."),
        ui.gap("s"),
        ui.button("למוצרים להתאוששות", "{store_url}"),
        ui.gap(), ui.note("שאלה? עונים למייל הזה ונחזור אלייך."),
      ]);
      const later = mail("אחרי הלידה · המשך", "איך את מרגישה, {first_name}?", code ? `הקוד ${code} מחכה לך` : "חשבנו עלייך", [
        ui.logo(), ui.gap("s"),
        ui.title("חשבנו עלייך"),
        ui.body("היי {first_name}, עברו כבר {baby_age} מאז הלידה. רצינו לבדוק מה שלומך, ולהזכיר שאנחנו כאן אם צריך משהו."),
        ...ui.code(code, "ובשבילך, הטבה לקנייה הבאה:"),
        ui.gap("s"),
        ui.button("לחנות", "{store_url}"),
      ]);
      return {
        emails: [hello, later],
        sms: [],
        flow: { name: "אחרי הלידה", trigger: "אחרי הלידה", lookback: 14, steps: [send(hello), wait(45, "ימים"), when("paid", "no", [send(later)])] },
      };
    },
  },
];

export function recipeByKey(key: string) {
  return RECIPES.find((recipe) => recipe.key === key) ?? null;
}

export type EmailStarter = { key: string; name: string; detail: string; build: (options: RecipeOptions) => MarketingEmail };

export const EMAIL_STARTERS: EmailStarter[] = [
  {
    key: "sale",
    name: "מבצע",
    detail: "כותרת גדולה, קוד הטבה וכפתור לחנות. לקמפיין חד-פעמי.",
    build: ({ color, code }) => {
      const ui = kit(color);
      return mail("מבצע", "מבצע חדש ב-{store_name}", "רק לזמן מוגבל", [
        ui.logo(), ui.gap("s"),
        ui.title("מבצע חדש התחיל"),
        ui.body("היי {first_name}, פתחנו מבצע לזמן מוגבל על המוצרים האהובים שלנו."),
        ...ui.code(code || "SALE", "הקוד למבצע:"),
        ui.gap("s"),
        ui.button("לקנייה במבצע", "{store_url}"),
      ]);
    },
  },
  {
    key: "launch",
    name: "מוצר חדש",
    detail: "תמונה, כמה מילים על המוצר וכפתור לעמוד שלו.",
    build: ({ color }) => {
      const ui = kit(color);
      return mail("מוצר חדש", "חדש ב-{store_name}", "הכירו את המוצר החדש שלנו", [
        ui.logo(), ui.gap("s"),
        blankBlock("image"),
        ui.title("הכירו את החדש שלנו"),
        ui.body("היי {first_name}, עבדנו עליו הרבה זמן והוא סוף סוף כאן. כתבו כאן במשפט או שניים למה הוא מיוחד."),
        ui.gap("s"),
        ui.button("לעמוד המוצר", "{store_url}"),
      ]);
    },
  },
  {
    key: "news",
    name: "עדכון וטיפים",
    detail: "ניוזלטר קצר: כותרת, שני פסקאות וקישור לאתר.",
    build: ({ color }) => {
      const ui = kit(color);
      return mail("ניוזלטר", "מה חדש ב-{store_name}", "כמה דברים שרצינו לשתף", [
        ui.logo(), ui.gap("s"),
        ui.title("מה חדש אצלנו"),
        ui.body("היי {first_name}, כמה דברים שרצינו לשתף איתכם החודש."),
        ui.line(),
        ui.subtitle("טיפ החודש"),
        ui.body("כתבו כאן טיפ קצר שקשור למוצרים שלכם."),
        ui.line(),
        ui.button("לאתר", "{store_url}"),
      ]);
    },
  },
  ...RECIPES.flatMap((recipe) => recipe.key === "cart" || recipe.key === "welcome" || recipe.key === "review" ? [{
    key: recipe.key,
    name: recipe.key === "cart" ? "תזכורת לעגלה" : recipe.key === "welcome" ? "ברוכים הבאים" : "בקשת ביקורת",
    detail: recipe.key === "cart" ? "המוצרים שבעגלה, הסכום וכפתור להשלמת ההזמנה." : recipe.key === "welcome" ? "היכרות עם החנות וקוד הטבה להזמנה הראשונה." : "בקשה לחוות דעת אחרי שההזמנה הגיעה.",
    build: (options: RecipeOptions) => {
      const emails = recipe.build(options).emails;
      return emails[recipe.key === "welcome" ? 1 : 0] as MarketingEmail;
    },
  }] : []),
];
