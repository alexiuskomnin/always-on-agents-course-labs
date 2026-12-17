# Лаба 3: x-ray у multi-tenancy, віддалена пам'ять агента

> **Завдання:**
> 1. Розгорнутися на GitHub Codespace або на своїй інфраструктурі. Приклад коду: [abox, гілка kagent-1.0](https://github.com/den-vasyliev/abox/tree/kagent-1.0).
> 2. Налаштувати auth для x-ray в multi-tenancy режимі (це два MCP-виклики).
> 3. Налаштувати свого будь-якого або always-on агента на віддалену пам'ять (два параметри в агенті).
> 4. Спробувати різні кейси управління пам'яттю, наприклад, запам'ятати / проаналізувати / забути.
> 5. Якщо вже використовуєте свій інструмент роботи з пам'яттю, поділіться досвідом для порівняння.

Статус: виконано.

Розгортаюсь на своїй інфраструктурі: Talos з лаби 2. З `kagent-1.0` беру тільки x-ray (і, можливо,
ego), kagent не ставлю. Чому і що з abox іде в які лаби, описано в [abox-on-talos.md](../abox-on-talos.md).

## Що є після лаби 2 і що міняю

| | Лаба 2 | Лаба 3 |
|---|---|---|
| Пам'ять alwayson | `xray-graph`, `serve-snapshots -store=cells`, ns `xray-graph` | той самий реліз |
| Auth | один спільний токен з файлу (`-auth-token-file`, Secret `xray-graph-token`) | `-require-token`: кожен клієнт зі своїм токеном агента |
| Tenant | немає, одна карта `session` | tenant `alwayson`, URL `/mcp/t/alwayson` |
| Адмін | немає | агент `admin`, його токен x-ray друкує в лог один раз при першому старті |
| Memory server `xray` (ns `xray`, dev mode) | стоїть, не використовується | вирішую: прибрати або теж перевести в token mode |

## 1. Розгорнутися

Нюанс: admin-агента x-ray створив ще в лабі 2, при першому старті (cell `a-e420...`, `admin: true`),
а лог з його токеном зник після рестарту пода. Спільний токен з лаби 2 не admin. Тому видаляю
admin cell, і x-ray при старті створює нового admin.

```bash
cd lab-3
# values з лаби 2, але -require-token замість -auth-token-file (як у abox kagent-1.0 releases/xray.yaml)
kubectl --context admin@homelab -n xray-graph delete memorycell -l xray.triageagent.dev/store=agent
helm --kube-context admin@homelab upgrade --install xray-graph oci://ghcr.io/triageagent-dev/charts/xray \
  --version 2.13.0 -n xray-graph -f manifests/xray-graph-values.yaml
kubectl --context admin@homelab -n xray-graph logs deploy/xray-graph -c xray | grep -A4 'X-Ray: no working admin'
```

> Після upgrade у лозі `first admin created` і `tenancy: ... agents=1 tenants=0`. Admin-токен зберігаю
> в `.secrets/admin.token` (у `.gitignore`). Токен має `-` і `_`, тож `grep -o 'xat_[A-Za-z0-9_]*'`
> його обрізає, беру `xat_[^[:space:]]*`.

## 2. Auth у multi-tenancy (два MCP-виклики)

Обидва на `/mcp/admin` з `Authorization: Bearer <admin token>`:

| Виклик | Аргументи | Що дає |
|---|---|---|
| `tenant_create` | `{"tenant": "alwayson"}` | простір пам'яті |
| `agent_create` | `{"agent": "alwayson", "tenants": ["alwayson"]}` | агента і його токен `xat_...` (показується один раз) |

> У 2.13 так само, як в abox 2.12: `agent_create` з `tenants` створює агента з `tenants: null`, і його
> токен отримує 401 навіть на своєму `/mcp/t/<tenant>`. Потрібен третій виклик, `agent_grant`.
> Скрипт [xray-admin.sh](scripts/xray-admin.sh) `setup` робить усі три.

Другий tenant для перевірки ізоляції: `lab3-other` з агентом `other`.

## 3. Агент на віддалену пам'ять (два параметри)

| Параметр alwayson | Було | Стало |
|---|---|---|
| `--mcp-server=xray=...` | `http://xray-graph.xray-graph.svc.cluster.local` | `.../mcp/t/alwayson` |
| `MCP_XRAY_TOKEN` | спільний токен з `alwayson-secrets` | токен агента `alwayson` |

```bash
cd lab-3
kubectl --context admin@homelab -n alwayson patch secret alwayson-secrets --type merge \
  -p "{\"stringData\":{\"xray-token\":\"$(jq -r '.result.content[0].text | fromjson | .token' .secrets/alwayson.json)\"}}"
sed "s#ALWAYSON_IMAGE#ghcr.io/alexiuskomnin/alwayson:7f0ea00#" manifests/alwayson.yaml \
  | kubectl --context admin@homelab apply -f -
kubectl --context admin@homelab -n alwayson rollout restart deploy/alwayson
kubectl --context admin@homelab -n alwayson rollout status deploy/alwayson
```

> Після `agent_grant` у лозі alwayson `xrayConnected: true`. Нотатки tenant живуть у мапі `mem.alwayson`.
> Одразу після старту alwayson спробував `forget` на чотири старі нотатки з мапи `session` (лаба 2)
> і отримав `forget removes only agent notes in map "mem.alwayson"`. Тобто старі нотатки він бачить,
> а стерти не може.

## 4. Кейси управління пам'яттю

| # | Кейс | Як | Що вийшло |
|---|---|---|---|
| 1 | Запам'ятати | "запам'ятай, що namespace lab2-sandbox тимчасовий" | Free note у `mem.alwayson`, без TTL. Хоча в alwayson `xrayMemoryMap: session`, x-ray пише в мапу tenant |
| 2 | Згадати після рестарту | `rollout restart`, "що ти знаєш про lab2-sandbox?" | "Тимчасовий" з пам'яті. Нотатку про ImagePull з лаби 2 назвав expired і не видав за поточний стан |
| 3 | Проаналізувати | "які проблеми повторювались за тиждень? спирайся на пам'ять" | Три патерни: readiness на 8091 (наші ж рестарти), reboot 13.12, ImagePull. Розділив свіже і історичне |
| 4 | Оновити | "кластер на одному міні-ПК, рестарти для економії енергії це норма" | Нова нотатка, епізод 13.12 тепер "очікувана поведінка". Старий патерн не оновлений, звів їх у відповіді. Службові нотатки дублює: 6 `usage` за день |
| 5 | Забути | "забудь усе про lab2-sandbox" | Перша спроба: помилка формату, передав `project` замість `qn`. З підказкою "через forget за qn" стер усі 17 нотаток tenant, а не 2 |
| 6 | Ізоляція | токен `other` | `/mcp/t/alwayson` і `/mcp/admin`: 401. Але мапу `session` з лаби 2 `other` читає через `search_graph` |
| 7 | Відкликання | `agent_rotate alwayson`, старий токен у поді | Кожен `search_graph` / `remember` з пода: `Unauthorized`. Агент чесно сказав, що пам'ять недоступна. Новий токен у Secret, рестарт, знову `xrayConnected: true` |

> Кейс 5 найцікавіший. `recall` з `query` не фільтрує, а тільки сортує нотатки ("with a query it ranks
> notes by it"), порогу немає. Агент вважав, що всі 17 результатів про lab2-sandbox, і на кожен зробив
> `forget`. Кожен виклик успішний, тож зі свого боку він усе зробив правильно. Перевірити `attrs.about`
> (`lab2-sandbox` проти `talos-homelab`) він не здогадався. Пошук семантичний, а видалення точне.
>
> `forget` має два режими: memory за `project` + `name` і free note за `qn`. Модель їх плутає, про це
> Денис і казав на лекції: чим простіші параметри в tool, тим менше помилок. Після кейсу 5 факт про
> кластер агент записав уже як memory (`talos-homelab/expected-reboot-behavior`): без TTL, повторний
> запис з тим самим `project` + `name` замінює його, а не дублює.
>
> Мапа `session` з лаби 2 (13 нотаток) лишилась у cells, x-ray вантажить її при старті як граф і віддає
> через `search_graph` будь-якому tenant. Писати чи робити `forget` у ній tenant не може. Ізоляція
> тримається для `mem.<tenant>`, а старі мапи з режиму без tenants треба прибирати окремо.

## 5. Порівняння з моїм інструментом пам'яті

Щодня користуюсь пам'яттю Claude Code: файли з frontmatter і індекс `MEMORY.md`, який
завантажується в кожну сесію. Ще є graphify (код і документи в граф знань).

| | x-ray | Пам'ять Claude Code |
|---|---|---|
| Де живе | MemoryCells у кластері | Markdown-файли на диску |
| Хто вирішує, що писати | агент, через інструкцію в промпті | агент, за правилами в системному промпті |
| Пошук | гібридний (ембединги + граф) | індекс завжди в контексті, файли читаються на вимогу |
| Ділитися між агентами | tenant + токени | ні, тільки один користувач на машині |
| Забути | `forget` | видалити файл і рядок в індексі |
| Плюси | Пам'ять живе окремо від агента і переживає рестарт. Кілька агентів підключаються до однієї пам'яті, кожен зі своїм токеном, і токен можна відкликати миттєво | |
| Мінуси | `forget` за результатами семантичного пошуку може стерти зайве, а відновити видалене нічим. Агент дублює службові нотатки. Стара мапа з режиму без tenants лишилась видимою для всіх | |
