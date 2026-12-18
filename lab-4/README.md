# Лаба 4: alwayson на AX, планування задач

> **Завдання:**
> 1. Розгорнутися в abox та пофіксити доступ always-on агента до xray та k8s/gh mcp.
> 2. Ознайомитися з AX та AX Studio (неофіційний UI для substrate): [google/ax](https://github.com/google/ax), [agentexecutor/studio](https://github.com/agentexecutor/studio#quick-start) (вже встановлено), [abox, гілка feat/ax-studio](https://github.com/den-vasyliev/abox/tree/feat/ax-studio).
> 3. Запустити sample sandbox та ознайомитися з можливостями контролерів AX.
>
> MAX: додати власну логіку до always-on агента по управлінню акторами та плануванню завдань ("cluster report in 5 min").
>
> Optional: [codelab Agent Substrate in a nutshell](https://codelabs.developers.google.com/codelabs/agent-substrate-nutshell).

Статус: вимагає доопрацювання. Talos, Substrate, AX, sample sandbox і alwayson як AX Task працюють (2026-12-17). MAX ще не робив.

abox не піднімаю в KinD, а розбираю на компоненти і ставлю в Talos з лаб 2 і 3. З гілки
`feat/ax-studio` беру Agent Substrate, AX і AX Task з чарту alwayson. Що з abox куди йде, описано в
[abox-on-talos.md](../abox-on-talos.md).

```mermaid
flowchart TB
    subgraph mac ["Mac"]
        STUDIO["AX Studio :8080, ax CLI"]
    end

    subgraph talos ["Talos кластер admin@homelab"]
        direction TB
        KAPI["Kubernetes API"]

        subgraph ns_ax ["ns ax-system"]
            AXS["ax-server, ax-postgres"]
            SEC["Secrets<br/>alwayson-ate-xray, alwayson-github"]
        end
        subgraph ns_ate ["ns ate-system"]
            SUB["Agent Substrate<br/>podcert, postgres, atelet, controller"]
            EGR["atenet egress<br/>підставляє ключі"]
        end
        subgraph ns_def ["ns default"]
            TASK["WorkerPool ax-pool<br/>AX Task alwayson, gVisor<br/>simple-task"]
        end

        subgraph ns_ao ["ns alwayson"]
            POD["alwayson, лаба 2"]
        end
        subgraph ns_mcp ["ns mcp"]
            KMCP["kubernetes-mcp-server<br/>read-only"]
        end
        subgraph ns_gw ["ns agentgateway-system"]
            GW["ai-gateway<br/>*.talos-aw.home.oydev.me"]
        end
        subgraph ns_xg ["ns xray-graph"]
            ROUTE["HTTPRoute xray"]
            XR["x-ray, token mode<br/>tenant alwayson"]
            TEN["tenant alwayson-ate"]
        end
    end

    GH["GitHub"]

    POD -->|"MCP"| XR
    POD --> KMCP
    KMCP --> KAPI
    POD -->|"GitHub MCP"| GH

    STUDIO -.-> AXS
    AXS -.->|"create, resume, suspend"| SUB
    SUB -.-> TASK
    TASK -.-> EGR
    SEC -.->|"ключі"| EGR
    EGR -.->|"Bearer"| GW
    GW -.-> ROUTE
    ROUTE -.-> TEN
    EGR -.->|"tlsPassthrough"| KAPI
    EGR -.->|"Bearer"| GH

    classDef old fill:#f3f4f6,stroke:#374151,stroke-width:2px,color:#111827
    classDef new fill:#ffffff,stroke:#374151,stroke-width:2px,stroke-dasharray:6 4,color:#111827
    class POD,KMCP,KAPI,GH,GW,XR old
    class STUDIO,AXS,SEC,SUB,EGR,TASK,ROUTE,TEN new
    style talos fill:#f8fafc,stroke:#1f2937,stroke-width:3px,color:#111827
    style mac fill:#f8fafc,stroke:#374151,stroke-width:2px,color:#111827
    style ns_ao fill:#ffffff,stroke:#374151,color:#111827
    style ns_mcp fill:#ffffff,stroke:#374151,color:#111827
    style ns_gw fill:#ffffff,stroke:#374151,color:#111827
    style ns_xg fill:#ffffff,stroke:#374151,color:#111827
    style ns_def fill:#ffffff,stroke:#374151,color:#111827
    style ns_ax fill:#ffffff,stroke:#374151,stroke-width:2px,stroke-dasharray:6 4,color:#111827
    style ns_ate fill:#ffffff,stroke:#374151,stroke-width:2px,stroke-dasharray:6 4,color:#111827
    linkStyle default stroke:#6b7280,stroke-width:2px
```

Штрихом те, що додаю в лабі 4.

## Talos

> - Substrate потрібні `proxy_arp` і `proxy_ndp`. В abox їх вмикає DaemonSet з `kind-nodes.yaml`, у Talos задаю через machine config.
> - atelet і воркери монтують `hostPath`. На `default` діє PSA `baseline`, і server dry-run такий под відхиляє.

`tf_talos/modules/talos-cluster/patches/common/06-sysctls.yaml`:

```yaml
params:
  user.max_user_namespaces: "11255"
  net.ipv4.conf.all.proxy_arp: "1"
  net.ipv6.conf.all.proxy_ndp: "1"
```

```sh
cd ~/Projects/homelab/tf_talos
(cd modules/talos-cluster && terraform test)
terraform -chdir=envs/converged plan -out=converged.tfplan
terraform -chdir=envs/converged apply -parallelism=1 converged.tfplan
talosctl -n 192.168.88.76,192.168.88.77,192.168.88.78 read /proc/sys/net/ipv4/conf/all/proxy_arp
```

> Sysctl застосувались без перезавантаження нод.

```sh
kubectl config view --minify --flatten --context admin@homelab > ~/.kube/homelab-only.yaml
export KUBECONFIG=~/.kube/homelab-only.yaml   # seed.sh бере поточний контекст
kubectl create ns ate-system                  # Substrate ще немає, а мітка потрібна до atelet
for ns in ate-system default; do
  kubectl label ns $ns pod-security.kubernetes.io/enforce=privileged --overwrite
done
```

## Agent Substrate

> - Порядок з `releases/substrate.yaml`: CRDs, podcert, postgres, atelet, substrate. Flux не використовую: `dependsOn` замінює порядок команд.
> - `ate-api-authentication` в abox налаштований під kind: issuer `https://kubernetes.default.svc.cluster.local`. У Talos issuer `https://192.168.88.75:6443` (`kubectl get --raw /.well-known/openid-configuration`).
> - Postgres живе в ns `kagent`, хоча сам kagent я не ставлю.
> - `seed.sh` створює й зайве: секрети для kagent і ego, `agentgateway-https`, `egress-ca-bundle`, три секрети `alwayson-*` в ns `alwayson`. Мої секрети з лаби 2 не чіпає.
> - Gemini ключ не передаю: task працює на OpenAI. `seed.sh` покладе в `alwayson-gemini` плейсхолдер `unset`, його ніхто не читає.
> - postRenderer з CA-бандлом для egress пропускаю: `ai-gateway` має сертифікат Let's Encrypt.
> - `releases/crds/substrate-crds.yaml` не CRDs, а Flux `HelmRelease` і `OCIRepository`. Flux у кластері є, тож після `kubectl apply` CRDs поставив він. HelmRelease не видаляю: Flux прибере разом з ним і CRDs.

```sh
cd ~/Projects/Learning/fwdays_ai_reliability/abox
git switch feat/ax-studio
R=releases/substrate.yaml
CH=oci://ghcr.io/kagent-dev/substrate/helm

kubectl apply --server-side -f releases/crds/substrate-crds.yaml
kubectl create ns kagent
sec() { kubectl -n alwayson get secret alwayson-secrets -o jsonpath="{.data.$1}" | base64 -d; }
GITHUB_PERSONAL_ACCESS_TOKEN=$(sec github-token) bash scripts/seed.sh

helm upgrade --install substrate-podcert $CH/substrate-podcert --version 1.0.1 \
  -n podcertificate-controller-system --create-namespace

yq 'select(.kind != "HelmRelease" and .kind != "OCIRepository")' $R \
  | sed 's#issuer: https://kubernetes.default.svc.cluster.local#issuer: https://192.168.88.75:6443#' \
  | kubectl apply -f -

yq 'select(.metadata.name == "substrate-atelet" and .kind == "HelmRelease").spec.values' $R > /tmp/atelet.yaml
helm upgrade --install substrate-atelet $CH/substrate-atelet --version 1.0.1 -n ate-system -f /tmp/atelet.yaml

yq 'select(.metadata.name == "substrate" and .kind == "HelmRelease").spec.values' $R > /tmp/substrate.yaml
helm upgrade --install substrate $CH/substrate --version 1.0.1 -n ate-system -f /tmp/substrate.yaml

kubectl -n ate-system get pods
kubectl get workerpools -A
```

> - Усі поди Running. Warning-події на старті (`credential bundle is not issued yet`, проби) минають самі.
> - Cilium тут з `kube-proxy-replacement` і vxlan, а abox тестують на iptables kube-proxy. Боявся за мережу воркерів і egress, але sample sandbox показав, що все працює.

## AX і Studio

> `ax install` не запускаю: він чекає Envoy `atenet-router` і падає. Ставлю `releases/ax.yaml`.

```sh
kubectl apply -f releases/ax.yaml
kubectl -n ax-system rollout status deploy/ax-server
```

`scripts/ax.sh` зашитий на kind (`kind-$CLUSTER`), міняю контекст на `admin@homelab`:

```sh
sed 's#kind-\$CLUSTER#admin@homelab#g' scripts/ax.sh > /tmp/ax-talos.sh
bash /tmp/ax-talos.sh          # Studio на http://127.0.0.1:8080
~/.ax/bin/ax --context admin@homelab get tasks
```

> - `ax-server` кілька разів перезапускається, поки не готовий `ax-postgres`.
> - `ax.sh` дописує PATH тільки в `~/.bashrc`. У zsh кличу `~/.ax/bin/ax`.
> - WorkerPool `ax-pool`: 2 воркери, sandbox-клас `gvisor`.

## alwayson як AX Task

> - Task з чарту не беру: він на upstream-образі, а той уміє тільки Gemini. Gateway і Task з чарту переписав під OpenAI у [alwayson-task.yaml](manifests/alwayson-task.yaml), прапорці ті самі, що в поді з лаби 3.
> - Образ з лаби 2 для task не підходить: у ньому тільки бінарник alwayson. Task запускає `kubernetes-mcp-server` і `github-mcp-server` як stdio і пише kubeconfig в `entrypoint.sh`. Тому збираю мій форк за Dockerfile з abox (`alwayson/image`).
> - Ключі task не тримає: OpenAI, x-ray і GitHub підставляє egress з секретів в `ax-system` з лейблом `ax.io/credential=true`.
> - x-ray для task іде через `ai-gateway`. Gateway пускає HTTPRoute тільки з `monitoring`, `kagent` і `agentregistry`, тому додаю `xray-graph` в `allowedRoutes` у `talos-flux`. До мерджу маршрут висить з `NotAllowedByListeners`.

Образ (той самий білдер, що в лабі 2):

```sh
cd ~/Projects/homelab/alwayson
export ATE_IMAGE=ghcr.io/alexiuskomnin/alwayson-ate:$(git rev-parse --short HEAD)
docker buildx build --builder rpi --platform linux/amd64 \
  --build-context alwayson=. \
  -t "$ATE_IMAGE" --push \
  ~/Projects/Learning/fwdays_ai_reliability/abox/alwayson/image
```

> - Новий пакет у ghcr знову private, роблю public в UI, як у лабі 2.
> - Перший образ з Dockerfile abox не запустив k8s MCP: alwayson писав `mcp server connect failed ... EOF`. Той самий образ у звичайному поді показав причину: `stat /etc/alwayson/conf.d: permission denied`. `COPY --chmod=0644 k8s-mcp.toml /etc/alwayson/k8s-mcp.toml` ставить 0644 і на каталог `/etc/alwayson`, який створює, і користувач 65532 туди не заходить. У своєму клоні abox поставив `--chmod=0755`.

Tenant і агент x-ray для task, тим самим скриптом, що в лабі 3. Токен агента x-ray показує один раз, тому пишу його у `.secrets`:

```sh
cd ~/Projects/homelab/always-on-course/always-on-agents-course-labs/lab-3/scripts
kubectl -n xray-graph port-forward svc/xray-graph 18080:80 &   # 8080 зайняла Studio
export XRAY_URL=http://localhost:18080 XRAY_ADMIN_TOKEN=$(cat ../.secrets/admin.token)
./xray-admin.sh call tenant_create '{"tenant":"alwayson-ate"}'
(umask 077; ./xray-admin.sh call agent_create '{"agent":"alwayson-ate","tenants":["alwayson-ate"]}' > ../.secrets/alwayson-ate.json)
./xray-admin.sh call agent_grant '{"agent":"alwayson-ate","tenant":"alwayson-ate"}'
```

Ключі для egress:

```sh
sec() { kubectl -n alwayson get secret alwayson-secrets -o jsonpath="{.data.$1}" | base64 -d; }
cred() { # secret key value
  kubectl -n ax-system create secret generic $1 --from-literal=$2="$3" --dry-run=client -o yaml \
    | kubectl label -f - --local ax.io/credential=true -o yaml | kubectl apply -f -
}
cred alwayson-ate-xray MCP_XRAY_TOKEN "$(jq -r '.result.content[0].text | fromjson | .token' \
  ~/Projects/homelab/always-on-course/always-on-agents-course-labs/lab-3/.secrets/alwayson-ate.json)"
cred alwayson-openai OPENAI_API_KEY "$(sec openai-api-key)"
```

> `alwayson-github` в `ax-system` уже створив `seed.sh`.

RBAC з чарту (ServiceAccount `alwayson-actor` і його токен), HTTPRoute і сам task:

```sh
cd ~/Projects/homelab/always-on-course/always-on-agents-course-labs/lab-4
helm template alwayson oci://ghcr.io/triageagent-dev/charts/alwayson --version 0.1.1 \
  --show-only templates/rbac.yaml | kubectl apply -f -
kubectl apply -f manifests/xray-httproute.yaml

# Substrate бере образ тільки з digest:
# "must be pinned by digest (changing the image invalidates snapshots)"
T=$(curl -fsS "https://ghcr.io/token?scope=repository:alexiuskomnin/alwayson-ate:pull" | jq -r .token)
DIGEST=$(curl -fsSI -H "Authorization: Bearer $T" -H "Accept: application/vnd.oci.image.index.v1+json" \
  https://ghcr.io/v2/alexiuskomnin/alwayson-ate/manifests/${ATE_IMAGE##*:} \
  | awk -F': ' 'tolower($1)=="docker-content-digest"{print $2}' | tr -d '\r')
export IMAGE=$ATE_IMAGE@$DIGEST
export KUBE_TOKEN=$(kubectl -n alwayson get secret alwayson-actor-token -o jsonpath='{.data.token}' | base64 -d)
export KUBE_CA_DATA=$(kubectl -n alwayson get secret alwayson-actor-token -o jsonpath='{.data.ca\.crt}')
(umask 077; envsubst '${IMAGE} ${KUBE_TOKEN} ${KUBE_CA_DATA}' < manifests/alwayson-task.yaml > /tmp/alwayson-task.yaml)
ax apply -f /tmp/alwayson-task.yaml && rm /tmp/alwayson-task.yaml
ax resume task alwayson
ax describe task alwayson
```

> - Task стартує за 8 с. Логи actor-а пише воркер `ax-pool`, на який він сів: `kubectl -n default logs <pod ax-pool>`.
> - Новий образ означає новий digest: `ax delete task alwayson` і знову `ax apply`.
> - `ax ssh` працює тільки з `debug: true`. Для перевірки чату вмикаю його при рендері, у маніфест не пишу: `... | yq '(select(.kind=="Task") | .spec.debug) = true' > /tmp/alwayson-task.yaml`.

Перевірка в чаті task: "перелічи Warning events в `ate-system`, знайди останній тег
`ghcr.io/den-vasyliev/abox`, запам'ятай це". Чат alwayson слухає `:8090` всередині sandbox:

```sh
ax ssh alwayson -- wget -qO- --header 'Content-Type: application/json' \
  --post-data '{"messages":[{"role":"user","text":"..."}]}' http://127.0.0.1:8090/api/chat
```

### Що вийшло

> - **MCP:** з виправленим образом підключились x-ray (12 тулів), k8s (15) і GitHub (27).
> - **x-ray:** через egress і `ai-gateway` з першого разу, `xrayConnected: true`. `no maps registered` не бачив.
> - **k8s:** egress `tlsPassthrough` до API працює, alwayson дивиться events.
> - **OpenAI:** egress підставляє ключ замість `replaced-by-egress`, чат відповідає.
> - **GitHub:** тег `den-vasyliev/abox` агент не знайшов. Не пускає `--github-allow-owners=triageagent-dev,kagent-dev`, а не мережа: агент сам про це сказав. Для `triageagent-dev/alwayson` відповідь "тегів немає" правильна, перевірив через `gh`.
> - **Пам'ять:** агент викликав `get_events`, чотири GitHub-тули і `xray_remember`. Нотатка лягла в `mem.alwayson-ate`, `recall` агентом `alwayson-ate` її бачить. Tenant `alwayson` не перевіряв.

## Sample sandbox

```sh
curl -fsSL https://raw.githubusercontent.com/google/ax/main/examples/simple.yaml | ax apply -f -
ax resume task simple-task          # нова task стартує Suspended
ax ssh simple-task -- ls -la /workspace
ax suspend task simple-task         # checkpoint /workspace
ax resume task simple-task
ax ssh simple-task -- ls -la /workspace
ax delete task simple-task
```

> - Actor сів на воркер `ax-pool` на `talos-node-0`, Running за 5 с після resume. Ядро `4.19.0-gvisor`, адреса `169.254.17.2/30`.
> - `ax ssh` ходить до sandbox через `atenet-router`, отже мережа sandbox-ів на Cilium з vxlan працює. У `simple.yaml` уже є `debug: true`.
> - Перед suspend записав `/workspace/marker.txt`. Resume за 0,6 с на той самий воркер, файл на місці.
> - Snapshot лежить у rustfs (`gs://ate-snapshots/atespaces/default/actors/...`). Скільки важить, не дивився.
> - `wget https://example.com` з sandbox дає `bad address`: без Gateway назовні не вийти.

## MAX: "cluster report in 5 min"

Агент планує задачу, у потрібний час піднімає spot (AX Task), spot збирає дані й відповідає, а
потім його видаляють. Пастка з лекції: делегувати одразу не можна, бо spot збере дані зараз і
через 5 хвилин віддасть застарілий звіт. Збирати треба в момент T.

Тули, які додаю в alwayson:

- `schedule_task(goal, in_minutes | at, every?)` повертає id;
- `list_tasks`, `cancel_task(id)`;
- `list_actors`, `suspend_actor`, `resume_actor` через AX gRPC, як `internal/durable/tasks.go` у `feat/temporal-demo`.

```mermaid
sequenceDiagram
    participant U as я, чат
    participant L as alwayson
    participant AX as ax-server
    participant S as spot
    U->>L: cluster report in 5 min
    L-->>U: заплановано на 14:35, id
    Note over L: таймер
    L->>AX: create + resume ao-report-id
    AX->>S: actor на ax-pool
    S->>S: k8s MCP, x-ray recall
    S-->>L: звіт
    L->>AX: delete
    L-->>U: звіт у чат
```

Перевірка:

1. "cluster report in 5 min", а на 2-й хвилині ламаю деплоймент (`image: nginx:does-not-exist`). Поломка має бути у звіті.
2. "кожні 10 хвилин про ate-system, 3 рази": після третього задача закривається сама.
3. `cancel_task` до спрацювання: actor не створюється.
4. Рестарт пода між плануванням і спрацюванням: задача губиться, бо таймер у пам'яті. Цю проблему закриває Temporal у [лабі 5](../lab-5/README.md).

> Spot read-only, 0.5 CPU / 768Mi, ліміт викликів моделі на задачу.
