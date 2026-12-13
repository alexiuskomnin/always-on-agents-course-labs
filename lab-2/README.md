# Lab 2

Щоб не заморачуватись зі своїм агентом, взяв готовий always-on агент
[triageagent-dev/alwayson](https://github.com/triageagent-dev/alwayson).

> **Завдання:** запустити always-on агента, додати йому MCP для k8s і GitHub і з їхньою допомогою
> знайти правильну версію образу substrate atecontroller.

```mermaid
flowchart LR
    user["User<br/>browser"]

    subgraph TALOS["Talos Kubernetes cluster"]
        traefik["Traefik<br/>ingress · basic auth"]
        api["Kubernetes API<br/>Events"]

        subgraph NS_AO["ns alwayson"]
            ao["alwayson<br/>agent · UI · chat"]
        end

        subgraph NS_MCP["ns mcp"]
            k8smcp["kubernetes-mcp-server<br/>read-only"]
        end

        subgraph NS_XG["ns xray-graph"]
            xg["x-ray graph<br/>agent memory · MemoryCells"]
        end

        subgraph NS_XRAY["ns xray"]
            xr["x-ray memory server<br/>not used yet"]
        end

        subgraph NS_SB["ns lab2-sandbox"]
            ate["atecontroller<br/>wrong image tag"]
        end
    end

    subgraph EXT["External"]
        ghmcp["GitHub MCP<br/>read-only"]
        openai["OpenAI API<br/>gpt-5.6-luna · chat, reflection"]
        gemini["Gemini API<br/>decision model"]
    end

    user --> traefik --> ao
    ate -.->|"ImagePullBackOff"| api
    ao -->|"watch Events"| api
    ao -->|"MCP"| xg
    ao -->|"MCP"| k8smcp
    k8smcp --> api
    ao -->|"MCP"| ghmcp
    ao -->|"LLM"| openai
    ao -->|"LLM"| gemini
```

## Namespaces

> `xray` і `xray-graph` на PSA `baseline`: sidecar embedder працює від root, а чарт не дає задати securityContext.

```sh
kubectl apply -f manifests/namespaces.yaml
```

## x-ray

> x-ray має два режими: memory server (`upsert_memory`, `search_memory`) і graph (`remember`, `recall`).
> Тут ставлю memory server для лаби 3, alwayson з ним не працює.

```sh
export XRAY_TOKEN="$(openssl rand -hex 24)"
kubectl -n xray create secret generic xray-mcp-token --from-literal=token="$XRAY_TOKEN"
helm upgrade --install xray oci://ghcr.io/triageagent-dev/charts/xray \
  --version 2.13.0 -n xray -f manifests/xray-values.yaml
```

## x-ray graph

> Той самий чарт у режимі `graph serve-snapshots`. З memory server alwayson падав з `tool 'remember' not found`.
>
> - Окремий namespace, бо MemoryCell `xray-system-configuration` у чарті має фіксоване ім'я.
> - Без `-store=cells` под падає в CrashLoopBackOff з `no *.graph.gob.gz snapshots`.

```sh
kubectl -n xray-graph create secret generic xray-graph-token --from-literal=token="$XRAY_TOKEN"
helm upgrade --install xray-graph oci://ghcr.io/triageagent-dev/charts/xray \
  --version 2.13.0 -n xray-graph -f manifests/xray-graph-values.yaml
```

## k8s MCP

> Окремий сервіс, а не stdio: образ alwayson distroless, у ньому немає `npx`.

```sh
helm upgrade --install kubernetes-mcp-server \
  oci://ghcr.io/containers/charts/kubernetes-mcp-server --version 0.1.3 \
  -n mcp -f manifests/k8s-mcp-values.yaml
```

## Образ alwayson

> - Білдер `rpi` arm64, а ноди amd64: upstream Dockerfile падав з `exec format error`. [Dockerfile.alwayson](Dockerfile.alwayson) крос-компілює Go без QEMU.
> - Новий пакет у ghcr private, под ловив `ImagePullBackOff` з `401`. Зробив пакет public в UI.
> - Збираю з [форку](https://github.com/alexiuskomnin/alwayson/tree/openai-provider), гілка `openai-provider`: в upstream немає OpenAI-провайдера і `--github-allow-owners` (чому, див. [Пошук правильного образу](#пошук-правильного-образу)).
> - Блок запускати з `lab-2/`: `$OLDPWD` вказує на неї після `cd`.

```sh
git clone -b openai-provider https://github.com/alexiuskomnin/alwayson ~/Projects/homelab/alwayson
cd ~/Projects/homelab/alwayson
gh auth refresh -s write:packages
gh auth token | docker login ghcr.io -u alexiuskomnin --password-stdin
export ALWAYSON_IMAGE=ghcr.io/alexiuskomnin/alwayson:$(git rev-parse --short HEAD)
docker buildx build --builder rpi --platform linux/amd64 \
  -f "$OLDPWD/Dockerfile.alwayson" \
  -t "$ALWAYSON_IMAGE" --push .
cd -
```

## alwayson

> - Chat і reflection ходять в OpenAI API (`gpt-5.6-luna`), Gemini лишився тільки для decision model. Витрати обмежує `--daily-cost-limit=1`.
> - На першому старті ще немає карти `session` (`no maps registered`), тому промпт reflection не записується. Лікується одним restart.

```sh
kubectl -n alwayson create secret generic alwayson-secrets \
  --from-literal=openai-api-key="$OPENAI_API_KEY" \
  --from-literal=gemini-api-key="$GEMINI_API_KEY" \
  --from-literal=xray-token="$XRAY_TOKEN" \
  --from-literal=github-token="$GITHUB_PAT"
kubectl -n alwayson create configmap alwayson-prompts \
  --from-file=$HOME/Projects/homelab/alwayson/docs/reflection-system-prompt.md \
  --from-file=$HOME/Projects/homelab/alwayson/docs/chat-system-prompt.md \
  --dry-run=client -o yaml | kubectl apply -f -
sed "s#ALWAYSON_IMAGE#$ALWAYSON_IMAGE#" manifests/alwayson.yaml | kubectl apply -f -
kubectl -n alwayson rollout restart deploy/alwayson
```

## Ingress

> У чату немає своєї авторизації, а кожен запит коштує грошей на OpenAI, тому basic auth.

```sh
export ALWAYSON_UI_PASSWORD="$(openssl rand -base64 18)"
kubectl -n alwayson create secret generic alwayson-basic-auth --type=kubernetes.io/basic-auth \
  --from-literal=username=alex --from-literal=password="$ALWAYSON_UI_PASSWORD"
kubectl apply -f manifests/alwayson-ingress.yaml
```

## atecontroller з хибним тегом

```sh
kubectl apply -f manifests/sandbox-atecontroller.yaml
```

## Пошук правильного образу

Для пошуку використовував два промпти: спершу k8s-тули, потім GitHub. Одне спільне питання
вичерпувало ліміт ходів моделі в чаті.

```text
У namespace lab2-sandbox под atecontroller у ImagePullBackOff. Через k8s-тули з'ясуй,
який образ він тягне і з якою помилкою. Нічого не змінюй у кластері.
```

```text
Тепер через github-тули знайди в kagent-dev/substrate (git-тег v1.0.1), який образ
atecontroller рендерить Helm-чарт substrate 1.0.1 з charts/substrate: реєстр, шлях і
формат тегу. Chart.yaml у git може мати заглушку версії, тому перевір, як реліз пакує
чарт (.github/workflows/release.yaml і скрипт, який він викликає). Дай правильний повний
образ і вкажи файли, з яких це видно.
```

На Gemini free tier постійно впирався в ліміти: 5 запитів на хвилину на модель, а одне питання
з тулами робить 4-8 викликів, тож чат ловив 429. Щоб не закидувати гроші на Gemini, довайбкодив
у [форку](https://github.com/alexiuskomnin/alwayson/tree/openai-provider) реалізацію LLM-інтерфейсу
alwayson для OpenAI-сумісного API (`--llm-base-url`). Такий API має і Ollama.

Хотів запустити модель локально на Mac (M3 Pro, 18 GB, контекст 32k), але вперся. На фейковому
інциденті з 3 проходами reflection на модель:

| Модель | Досліджує тулами | Медіана проходу |
|---|---|---|
| gemma4:e4b Q4_K_M | 0/3 | 94 с |
| gemma4:e4b Q8_0 | 0/3 | 56 с |
| qwen3.5:9b Q8_0 | 3/3 | 300 с, 2 з 3 у таймаут |
| gpt-oss-20b Q3_K_M | 0/3 | 83 с |

Причину інциденту в чаті не назвала жодна. До того ж з пода до Ollama на Mac ловив `connection refused`.

Вдало співпало, що на OpenAI у мене валялись $10, а провайдер під OpenAI API вже був готовий.
Взяв `gpt-5.6-luna`, довелось тільки вимкнути reasoning (`--llm-reasoning-effort=none`): з ним
модель не приймає тули в `/v1/chat/completions` і відповідає `HTTP 400`.

Далі вперся у власника репозиторію: alwayson дозволяє GitHub-тулам тільки `triageagent-dev`, і це
зашито в коді. Тому довідправив у форк ще `--github-allow-owners`. Після цього агент знайшов
правильний образ, а питання коштує центи.

> Правильний образ `ghcr.io/kagent-dev/substrate/atecontroller:v1.0.1`. Перевірив руками, не вірячи агенту на слово: тег `1.0.1` у ghcr дає 404, `v1.0.1` дає 200.

```sh
helm template x oci://ghcr.io/kagent-dev/substrate/helm/substrate --version 1.0.1 \
  | grep 'image:.*atecontroller'

repo=kagent-dev/substrate/atecontroller
tok=$(curl -s "https://ghcr.io/token?scope=repository:$repo:pull" | jq -r .token)
for t in 1.0.1 v1.0.1; do
  printf '%s → ' "$t"
  curl -s -o /dev/null -w '%{http_code}\n' -H "Authorization: Bearer $tok" \
    -H 'Accept: application/vnd.oci.image.index.v1+json' "https://ghcr.io/v2/$repo/manifests/$t"
done
```

```sh
kubectl -n lab2-sandbox set image deploy/atecontroller \
  atecontroller=ghcr.io/kagent-dev/substrate/atecontroller:v1.0.1
```

> Образ підтягнувся, далі под падає в CrashLoopBackOff: без CRD і конфігу Substrate він не працює.

## Скріншоти

Відповідь агента на обидва промпти:

<p>
  <img src="screenshots/step6-answer-1.png" alt="Відповідь на перший промпт" width="300">
  <img src="screenshots/step6-answer-2.png" alt="Відповідь на другий промпт" width="300">
</p>

До `--github-allow-owners`:

<img src="screenshots/step6-github-owner-denied.png" alt="GitHub owner не дозволений" width="300">
