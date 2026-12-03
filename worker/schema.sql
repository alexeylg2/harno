-- Число проверок обновлений за сутки (по киевскому времени). Больше ничего не хранится.
CREATE TABLE IF NOT EXISTS daily (day TEXT PRIMARY KEY, checks INTEGER NOT NULL);
-- Последний ответ GitHub о релизе: одна строка с id = 1.
CREATE TABLE IF NOT EXISTS feed (id INTEGER PRIMARY KEY, body TEXT NOT NULL, fetched_at INTEGER NOT NULL);
-- Пробный период: сколько бесплатных запросов использовала установка (случайный номер из приложения).
CREATE TABLE IF NOT EXISTS trial (install TEXT PRIMARY KEY, used INTEGER NOT NULL);
-- Пробные запросы всех установок за сутки — для потолка расходов и статистики.
CREATE TABLE IF NOT EXISTS trial_daily (day TEXT PRIMARY KEY, requests INTEGER NOT NULL);
