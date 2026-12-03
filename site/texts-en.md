# Тексты для скриншотов — EN

Снимает Claude, без участия пользователя: тестовая копия «TE Test» с английским интерфейсом запускается с `--open "<левое поле>" --style N --result "<правое поле>"`, модель не вызывается. Каждый кейс — в светлой и тёмной теме (`images/en/<кейс>.webp` и `<кейс>-dark.webp`). Компании и люди вымышленные.

Стили — стандартный набор на английском: Grammar ⌘1, Business style ⌘2, Translate EN ⌘3, Translate UA ⌘4, Reply to customer ⌘5, Shakespeare ⌘6.

---

## Кейс 1 — Grammar (⌘1) · Ollama · qwen3.5:9b → `case-1-grammar`

**Левое поле:**

```
hey, cant make it to the meeting today my car broke down. can we move it to tomorow 10am? ill send the slides tonight as a pdf if anything is unclear just text me
```

**Правое поле:**

```
Hey, can't make it to the meeting today — my car broke down. Can we move it to tomorrow at 10 a.m.? I'll send the slides tonight as a PDF. If anything is unclear, just text me.
```

## Кейс 2 — Business style (⌘2) · Claude · claude-sonnet-5-5 → `case-2-business`

**Левое поле:**

```
Look, this is the third time! The order arrived a week late again, our customers are furious and I'm tired of explaining. Either you fix your delivery or we start looking for another supplier.
```

**Правое поле:**

```
This is the third time an order has arrived a week late. Our customers are unhappy, and we keep having to explain the delays to them. Please resolve the delivery issue — otherwise we will have to look for another supplier.
```

## Кейс 3 — Translate EN (⌘3) · DeepL → `case-3-translate-en`

German → English: a supplier's reply, the language is detected automatically.

**Левое поле:**

```
Guten Tag, vielen Dank für Ihre Anfrage. Die 200 Tassen können wir bis zum 12. März liefern. Der Preis beträgt 4,80 € pro Stück, die Lieferung kostet 95 €. Soll ich die Bestellung bestätigen?
```

**Правое поле:**

```
Hello, thank you for your enquiry. We can deliver the 200 mugs by March 12. The price is €4.80 per mug, and delivery costs €95. Shall I confirm the order?
```

## Кейс 4 — Translate UA (⌘4) · DeepL → `case-4-translate-ua`

English → Ukrainian: a note to Ukrainian customers.

**Левое поле:**

```
Thank you for your order! It will ship tomorrow, and we'll text you the tracking number. If you have any questions, just reply to this message.
```

**Правое поле:**

```
Дякуємо за замовлення! Ми відправимо його завтра, а номер для відстеження надішлемо в SMS. Якщо маєте запитання, просто дайте відповідь на це повідомлення.
```

## Кейс 5 — Reply to customer (⌘5) · Claude · claude-sonnet-5-5 → `case-5-reply`

**Левое поле:**

```
Hi! How much is a monthly membership, and can I come for a trial workout first? I work until 7 pm — are you open in the evenings?
```

**Правое поле** (между абзацами — пустая строка):

```
Hi! A monthly membership is $49, and three months cost $129. Your first trial workout is free — just let us know when suits you and we'll book you in.

We're open every day from 7 am to 10 pm, so you'll easily make it after work.

Bring comfortable clothes and a change of shoes — we'll give you a towel at reception.
```

## Кейс 6 — Shakespeare (⌘6) · OpenAI · gpt-6.1-sol → `case-6-shakespeare`

**Левое поле:**

```
Neighbours, whose white car is parked by entrance 3? It's blocking the driveway and I need to leave for work at 8. Please move it.
```

**Правое поле:**

```
Good neighbours, hear me! Whose pale steed — I mean, white car — doth slumber by the third entrance like a cat upon the hearth? It barreth the driveway so that not even a mouse may pass, and I must away to my labours at the eighth hour, for my master waiteth not. I prithee, move it hence ere the cock grows hoarse!
```
