# Лаба 5: Temporal-цикли для alwayson

> **Завдання:**
> 1. Спробувати відтворити демо.
> 2. MAX: реалізувати будь-який Temporal workflow або "status in 5 minute".
> 3. Обрати workflow(s), що більше підходять під ваші завдання (дуже цінний досвід).

Статус: не готова. Є план і креслення, нічого ще не запущено.

Матеріали: технічний звіт демо (матеріали курсу)
і 35 патернів Temporal на прикладі triage (матеріали курсу).
Код: abox `feat/temporal-demo`, alwayson `feat/temporal-demo` (пакет `internal/durable/`). Обидва
клони в мене вже є: `~/Projects/Learning/fwdays_ai_reliability/abox` і `~/Projects/homelab/alwayson`.

## Що в демо (коротко, щоб не перечитувати звіт)

Агент той самий: події -> issues -> рішення -> reflection -> чат. Додано цикли в Temporal і sub-agent-и
(spots) як AX Tasks на Agent Substrate. Leader говорить з ax-server по gRPC, Substrate SDK не потрібен.

| Workflow | ID | Хто запускає |
|---|---|---|
| `LoopWorkflow` | `alwayson-reflection-loop` (10 хв), `alwayson-reasoning-loop` (30 хв) | leader при старті |
| `ReflectionWorkflow`, `ReasoningWorkflow` | `reflection-<date>-<time>`, `reasoning-...` | цикл, якщо є нові або змінені issues |
| `RCAWorkflow` | `rca-req-<hash>`, `rca-auto-<ns>-<obj>` | чат, tool `start_rca` |
| `WatchWorkflow` | `watch-<rca id>` | RCA, якщо попросили стежити: кожні 5 хв, до 30 хв |
| `SpotWorkflow` | `ao-<kind>-<id>-<n>` | child кожного з вищих, на окремій task queue |

Один прохід: таймер -> child workflow -> AX Task create + resume -> задача в кімнату Matrix ->
spot читає, викликає Claude і tools -> коротка відповідь у кімнату -> leader читає -> suspend Task.

## Креслення

```mermaid
flowchart TB
    subgraph mac ["Mac"]
        UI["браузер<br/>Temporal UI, Cinny, AX Studio"]
    end

    subgraph talos ["Talos кластер admin@homelab"]
        direction TB

        subgraph ns_lead ["ns alwayson-temporal"]
            LEAD["alwayson leader<br/>Temporal worker, Matrix AS"]
        end
        subgraph ns_tmp ["ns temporal"]
            TMP["Temporal start-dev<br/>SQLite на Longhorn"]
        end
        subgraph ns_mx ["ns matrix"]
            MX["continuwuity, Cinny<br/>#alwayson, #bus-rca"]
        end
        subgraph ns_ego ["ns ego"]
            EGO["ego<br/>трейси, токени, RSI"]
        end
        subgraph ns_app ["ns application"]
            APP["Application controller"]
        end
        subgraph ns_def ["ns default"]
            SPOT["spots ao-kind-id-n<br/>AX Tasks на ax-pool"]
            DEMO["demo-web"]
        end

        subgraph ns_ax ["ns ax-system"]
            AXS["ax-server"]
        end
        subgraph ns_ate ["ns ate-system"]
            SUB["Agent Substrate"]
            EGR["atenet egress<br/>підставляє ключі"]
        end
        subgraph ns_gw ["ns agentgateway-system"]
            GW["ai-gateway<br/>*.talos-aw.home.oydev.me"]
        end
        subgraph ns_xg ["ns xray-graph"]
            XR["x-ray"]
        end
        KAPI["Kubernetes API"]
    end

    GEM["Gemini"]
    CLA["Claude"]
    GH["GitHub"]

    LEAD -->|"workflows, timers"| TMP
    LEAD -->|"кімнати"| MX
    LEAD -->|"create, resume, suspend"| AXS
    LEAD -->|"OTLP"| EGO
    LEAD --> GEM
    LEAD -->|"Applications, events"| KAPI
    APP -->|"стан demo-web"| KAPI
    DEMO -.- KAPI

    AXS --> SUB
    SUB --> SPOT
    SPOT --> EGR
    EGR -->|"Bearer"| GW
    GW --> TMP
    GW --> MX
    GW --> EGO
    GW --> XR
    EGR --> CLA
    EGR --> GH
    EGR -->|"tlsPassthrough"| KAPI

    UI -.-> TMP
    UI -.-> MX
    UI -.-> AXS

    classDef old fill:#f3f4f6,stroke:#374151,stroke-width:2px,color:#111827
    classDef new fill:#ffffff,stroke:#374151,stroke-width:2px,stroke-dasharray:6 4,color:#111827
    classDef open fill:#fff7ed,stroke:#9a3412,stroke-width:2px,stroke-dasharray:6 4,color:#111827
    class AXS,SUB,EGR,GW,XR,KAPI,GH old
    class LEAD,TMP,MX,EGO,APP,SPOT,DEMO,UI,GEM new
    class CLA open
    style talos fill:#f8fafc,stroke:#1f2937,stroke-width:3px,color:#111827
    style mac fill:#f8fafc,stroke:#374151,stroke-width:2px,color:#111827
    linkStyle default stroke:#6b7280,stroke-width:2px
```

Сірим те, що вже стоїть з лаби 4, штрихом нове, помаранчевим відкрите питання.

> - **Leader** окремий від мого alwayson з лаби 2, звідси namespace `alwayson-temporal`. Ім'я ще не остаточне.
> - **Spots** ходять до Temporal, Matrix, ego і x-ray тільки через egress і `ai-gateway`, як task у лабі 4. Тому для кожного з них потрібен HTTPRoute, а namespace треба додати в `allowedRoutes` у `talos-flux`, як `xray-graph`.
> - **Temporal для spot-ів** це gRPC через gateway (`agentTemporal` у чарті). Чи пройде gRPC через `ai-gateway`, ще не перевіряв.
> - **Claude** для spot-ів: у демо це Anthropic workload identity federation (`--anthropic-*`). Не знаю, чи підніму це вдома, і чи можна spot-ам дати OpenAI, як task у лабі 4.
> - **Leader на Gemini**: у демо `--gemini`. У моєму форку є OpenAI-провайдер, але гілка `feat/temporal-demo` його не має.
> - **ego** ще не стоїть: namespace створив `seed.sh` у лабі 4, подів у ньому немає.

## 1. Відтворити демо

Відтворюю в Talos поверх лаби 4 (Substrate, AX, agentgateway уже стоять). Нові компоненти з abox
`feat/temporal-demo`, деталі в [abox-on-talos.md](../abox-on-talos.md):

| Компонент | Файл abox | Нотатка для Talos |
|---|---|---|
| Temporal `start-dev` (SQLite) | `releases/temporal.yaml` | PVC на Longhorn, UI через Traefik |
| Matrix (continuwuity) + Cinny | `releases/matrix.yaml` | PVC на Longhorn, Cinny через Traefik |
| Application controller | `releases/application.yaml` | чарт з `github.com/den-vasyliev/application`. RBAC читає всі ресурси, Secrets теж: на домашньому кластері приймаю |
| ego 0.10.3 | `releases/ego.yaml` | якщо не поставив у лабі 3 |
| alwayson з Temporal | `alwayson/chart` цієї гілки, alwayson `feat/temporal-demo` | знову тільки нові частини, мій Deployment з лаби 2 не перезатираю. Окремий namespace або окреме ім'я, вирішу на місці |

Ключі:

| Що | Як |
|---|---|
| Gemini (leader) | окремий Secret: у лабі 4 Gemini не було, `alwayson-gemini` там плейсхолдер `unset` |
| Claude для spot-ів | відкладено |
| GitHub токен | той самий, що в лабі 4 |
| Відео-аватар (Runway) | пропускаю, до лаби не стосується |

Сценарій перевірки, як у звіті:

```bash
# те саме, що make demo / demo-fix / demo-down, але kubectl напряму
kubectl apply -f alwayson/demo/demo-web.yaml        # тег, якого нема: відкривається issue
# у чаті: "start a root cause analysis (RCA) of demo-web", watch=true
kubectl -n default set image deploy/demo-web nginx=nginx:1.27   # правильний тег: Application Ready, issue закривається
kubectl delete -f alwayson/demo/demo-web.yaml --ignore-not-found
```

| Що перевіряю | Де |
|---|---|
| Два цикли стартують і сплять, якщо нічого нового | Temporal UI, історія `alwayson-*-loop` |
| Issue відкривається з blast radius 0.6 і severity від decision model | UI агента, Issues. Карта `abox-services` описує сервіси abox, тож для Talos `demo-web` має бути в карті, інакше подія йде в noise |
| RCA повертає першу гіпотезу одразу (Update), звіт пізніше | чат, `get_investigation` |
| Watch перевіряє кожні 5 хв і закінчується на "resolved" після `demo-fix` | Temporal, `#bus-rca` |
| Spot-и з'являються і засинають | AX Studio |
| Токени і трейси кожного кроку | ego |
| Рестарт пода leader-а посеред watch: workflow продовжується | `kubectl delete pod`, Temporal |

Останній рядок для мене головний: у лабі 4 мій таймер у пам'яті на рестарті губиться, тут не має.

Що вийшло, що ні:

| Крок | Результат | Нотатка |
|---|---|---|
| | | |

## 2. MAX: "status in 5 minutes" як Temporal workflow

Беру свою задачу з лаби 4 і переношу таймер у Temporal. Нового в коді мінімум, бо `WatchWorkflow`
вже вміє "чекай N хвилин, потім перевір через spot".

### `ReportWorkflow`

```mermaid
flowchart LR
    C["чат: status of ns X in 5 min"] -->|"tool schedule_report<br/>StartWorkflow, ID report-hash"| W["ReportWorkflow"]
    W --> T["durable timer до T<br/>Update: reschedule, cancel"]
    T --> S["SpotWorkflow child<br/>збирає дані в момент T"]
    S --> R["звіт у #alwayson<br/>нотатка в x-ray"]
    R -->|"every задано?"| T
    R -->|"ні або N разів"| E["кінець"]
```

| Деталь | Як |
|---|---|
| Запуск | tool `schedule_report(scope, in_minutes \| at, every_minutes?, times?)` у `internal/durable/tools.go`, поруч зі `start_rca` |
| ID | `report-<hash(scope, at)>`, щоб повторне прохання не створило дубль |
| Очікування | `workflow.NewTimer` до абсолютного часу T, як у `waitForCheck` |
| Керування | `SetUpdateHandler`: `reschedule(at)`, `cancel`, `status` з валідатором |
| Збір | child `SpotWorkflow` тільки після таймера, тому дані свіжі |
| Повтор | цикл з лічильником; на довгих серіях `ContinueAsNew` |
| Вихід | 5-10 рядків у `#alwayson`, нотатка `Knowledge:` у x-ray |

Альтернатива без коду workflow: Temporal Schedule (`temporal schedule create`) на `ReasoningWorkflow`
з потрібним scope. Підходить для "щоранку о 9", але не для "через 5 хвилин один раз з чату".

Перевірка:

1. "status of demo in 5 min", на 2-й хвилині `kubectl apply -f alwayson/demo/demo-web.yaml`. Звіт містить issue.
2. Рестарт leader-а на 3-й хвилині. Звіт все одно приходить у T.
3. `reschedule` на +2 хв і `cancel` через Update: у Temporal видно подію, spot не створюється.
4. "every 10 min, 3 times": три звіти, потім workflow `Completed`.

## 3. Які патерни мені підходять

Взяв 35 патернів з [docs.temporal.io/design-patterns](https://docs.temporal.io/design-patterns)
і відібрав ті, що закривають мої задачі на чергуванні: нічого не пропустити, не спамити,
і людина вирішує, чи це інцидент.

| Патерн | Сценарій | Чому саме він |
|---|---|---|
| Delayed Start | після релізу запустити перевірку через 10 хв: метрики помилок, latency, рестарти | Найчастіша причина інцидентів у моєму досвіді: поганий реліз. Перевірка, яка сама прокидається після кожного деплою, ловить саме їх |
| Event Accumulator | шторм Warning events від одного rollout -> одна issue після 45 с тиші | Один реліз дає десятки подій. Без цього spot стартує на кожну |
| Entity Workflow | один workflow на issue: події, severity, історія рішень | Зараз issues живуть у пам'яті агента і губляться на рестарті (обмеження з демо) |
| Polling External Services | watch до відновлення, як `WatchWorkflow` | Закрити issue тоді, коли кластер каже "здорово", а не коли модель так вирішила |
| Updatable Timer | "відклади на годину", "перевір зараз" | Людина керує, коли агент знову дивиться |
| Approval | spot пропонує дію (rollback, scale), людина погоджує в кімнаті, timeout -> ескалація | Агент read-only, будь-яка дія тільки через людину. Цей патерн готує це без зміни моделі прав |
| Fixed Wall-Time Retries | перша оцінка critical issue за 2 хв, включно з чергою | SLA на "що відбувається", а не на кількість спроб |
| Non-Retryable Errors | 403 від API, невідомий namespace | Не палити токени на те, що не зміниться |
| Fan-Out with Child Workflows | щоденний огляд усіх сервісів шматками по N | Один великий prompt на всі сервіси не влазить і дорогий |
| Schedules (не з 35, але з Temporal) | щоденні "health questions": CronJob, що не біг, PV майже повний, сертифікат скоро спливає | Передбачуваний клас проблем, для якого не треба LLM на детекцію, тільки на пояснення |

Що не беру і чому: Saga (агент нічого не змінює), MapReduce Tree, Sliding Window, Priority,
Fairness (немає такого масштабу), Long-Running Activity (spot і так ходить через child workflow).

Мій висновок для себе: статистика і правила детектять, Temporal тримає час і стан, LLM пояснює.
Першими беру **Delayed Start після релізу** і **Event Accumulator**, бо вони дають найбільше
сигналу на один виклик моделі.
