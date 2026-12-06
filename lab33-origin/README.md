# Лабораторная 3.3: сервер API с задержкой

Независимый Node.js-сервер для сравнения динамических запросов по обычному адресу хостинга и через домен Cloudflare. Он разворачивается отдельно от статического сайта Cloudflare Pages.

- `/` — статическая HTML-страница, `Cache-Control: public, max-age=300`.
- `/api/time` — ответ JSON после задержки в одну секунду; новое время и UUID в каждом ответе, `Cache-Control: no-store`.
- `/healthz` — быстрая проверка работоспособности.
- `Server-Timing: app;dur=...` — фактическое время искусственной обработки в миллисекундах.

CDN не может убрать заданную сервером секунду обработки. Сравниваем сетевую составляющую, HTTP-протоколы и время первого байта. Ускорение не предполагается заранее.

## Размещение на Render

Создать **Web Service**, подключить репозиторий `pavlik-vol/university` и указать:

| Поле | Значение |
| --- | --- |
| Branch | `main` |
| Root Directory | `lab33-origin` |
| Language / Runtime | `Node` |
| Build Command | `npm install --ignore-scripts --no-audit --no-fund` |
| Start Command | `npm start` |
| Instance Type | `Free` |
| Health Check Path | `/healthz` |

Зависимостей npm нет. Порт задаёт Render переменной `PORT`; сервер слушает `0.0.0.0`.

После публикации открыть выданный Render адрес и `/api/time`. Бесплатный сервер засыпает после простоя: перед замерами дождаться первого успешного ответа, затем сделать несколько прогревочных запросов. Задержку запуска спящего сервера учитывать отдельно.

Далее добавить `api.pavlick.dpdns.org` как пользовательский домен сервиса Render, выполнить его инструкции по проверке DNS и TLS, затем включить проксирование Cloudflare. Не менять DNS основного сайта `pavlick.dpdns.org`.

Обычный адрес `*.onrender.com` также проходит через инфраструктуру хостинга. Он служит базовым маршрутом к тому же приложению; это не измерение «голого» TCP-соединения с процессом Node.js.

## Проверка и локальный запуск

```sh
npm test
npm start
```

Из этой папки API доступен по `http://localhost:3000/api/time`.

## Измерение из Windows PowerShell

После развёртывания заменить `YOUR-SERVICE` настоящим именем Render:

```powershell
curl.exe -sS -o NUL -w 'connect=%{time_connect}; ttfb=%{time_starttransfer}; total=%{time_total}; http=%{http_version}\n' https://YOUR-SERVICE.onrender.com/api/time
curl.exe -sS -o NUL -w 'connect=%{time_connect}; ttfb=%{time_starttransfer}; total=%{time_total}; http=%{http_version}\n' https://api.pavlick.dpdns.org/api/time
```

Времена curl — в секундах. Сравнивать несколько повторов обоих маршрутов после прогрева; проверить отсутствие `HIT` и изменение `request_id`. Платный Argo и его пробный период для этого бесплатного сценария не подключаются. Проверка доступных HTTP/2, HTTP/3 и сжатия выполняется отдельно, с учётом возможностей клиента и тарифа.
