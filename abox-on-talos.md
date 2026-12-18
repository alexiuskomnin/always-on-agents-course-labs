# abox на Talos: розбираю на компоненти

abox ([den-vasyliev/abox](https://github.com/den-vasyliev/abox)) піднімає KinD і Flux, а Flux ставить
`releases/*.yaml` з OCI-артефакту. Мені потрібен не KinD, а компоненти в моєму Talos-кластері
(`admin@homelab`, Kubernetes 1.37, 3 ноди amd64, Cilium без kube-proxy, Longhorn). Тому беру з abox
тільки `releases/` і `scripts/seed.sh`, а ставлю руками через `helm` і `kubectl apply`, як у лабі 2.

Локальний клон: `~/Projects/Learning/fwdays_ai_reliability/abox`, `main` оновлений до `390671c`.
Гілки, з яких беру: `kagent-1.0` (лаба 3), `feat/ax-studio` (лаба 4), `feat/temporal-demo` (лаба 5).

## Що з abox і в якій лабі

| Компонент abox | Файл | Лаба | Беру? |
|---|---|---|---|
| x-ray 2.12, token mode (`-require-token`) | `releases/xray.yaml` | 3 | Так. Переводжу на нього свій `xray-graph` з лаби 2 |
| ego (оцінка агента по OTel-трейсах) | `releases/ego.yaml` | 3 | Так, якщо вистачить часу: знадобиться в лабі 5 |
| kagent 1.0 | `releases/kagent.yaml` | 3 | Ні. Мій агент alwayson, kagent тягне ще OpenAI-ключ і свою Postgres-схему |
| Agent Substrate 1.0.1: podcert, Postgres, rustfs, atelet, control plane | `releases/substrate.yaml`, `crds/substrate-crds.yaml` | 4 | Так, це основа AX |
| sysctl proxy ARP/NDP | `releases/kind-nodes.yaml` | 4 | Не DaemonSet, а патч Talos `SysctlConfig` |
| agentgateway + Gateway `agentgateway-external` | `releases/agentgateway.yaml` | 4 | Ні: agentgateway 1.8.1 (та сама версія) уже стоїть через Flux з Gateway `ai-gateway`. Task AX ходить до x-ray через нього |
| AX server + WorkerPool `ax-pool` | `releases/ax.yaml` | 4 | Так |
| alwayson chart (pod + AX Task) | `releases/alwayson.yaml`, `alwayson/chart` | 4 | Так, поруч зі своїм alwayson з лаби 2 |
| Temporal (`start-dev`, SQLite) | `releases/temporal.yaml` | 5 | Так |
| Matrix (continuwuity) + Cinny | `releases/matrix.yaml` | 5 | Так, кімнати spot-ів |
| Application controller | `releases/application.yaml` | 5 | Так, закриває issue при відновленні |
| KinD, OpenTofu, Flux bootstrap | `bootstrap/` | | Ні |

## Що в Talos уже готово (перевірено на кластері 2026-12-13)

3 ноди control-plane, Talos 1.14.7, Kubernetes 1.37.3, containerd 2.3.7.

- `siderolabs/gvisor` у schematic. Substrate все одно привозить свій `runsc` (SandboxConfig з `gvisor.tar.zstd`), тож це запас.
- User namespaces увімкнені (`patches/common/06-sysctls.yaml`, `user.max_user_namespaces: 11255`). Без них runsc падає з `no space left on device`.
- API `PodCertificateRequest` і `ClusterTrustBundle` є (`certificates.k8s.io/v1`), а саме їх вимагає Substrate.
- Longhorn 1.13 для PVC (Postgres, rustfs, Temporal, Matrix).
- agentgateway 1.8.1 через Flux (`infra-controllers` з talos-flux), Gateway `ai-gateway` на `192.168.88.91`, тільки HTTPS 443 для `*.talos-aw.home.oydev.me`. Сертифікат від Let's Encrypt (cert-manager, `letsencrypt-production`), wildcard резолвиться в LAN.
- Gateway API CRDs v1 (разом з `ListenerSet`, `TLSRoute`) уже є: CRDs gateway-api з abox не ставлю.
- Flux у кластері є, але курсові компоненти ставлю руками, як вирішив на початку.

## Ризики (перевіряю першими в лабі 4)

| Ризик | Чому | Що роблю |
|---|---|---|
| Cilium замість kube-proxy | abox пише, що Substrate зроблений і протестований на kube-proxy в iptables-режимі. atenet-router маршрутизує на адреси sandbox-ів. У мене `kube-proxy-replacement=true`, `routing-mode=tunnel` (vxlan), `bpf-lb-sock=false` (socket LB вимкнений, для gVisor це добре) | Ставлю і дивлюсь, чи доходить трафік до actor-а. Якщо ні, читаю issues Substrate про Cilium; крайній варіант: окремий Talos-кластер з kube-proxy |
| Proxy ARP для адрес sandbox-ів | У kind це DaemonSet `kind-node-sysctls`. Зараз `proxy_arp=0` на всіх трьох нодах. З vxlan-тунелем Cilium не факт, що допоможе, але без нього точно не запрацює | Додаю в `06-sysctls.yaml`: `net.ipv4.conf.all.proxy_arp: "1"`, `net.ipv6.conf.all.proxy_ndp: "1"` |
| Pod Security `baseline` за замовчуванням у Talos | atelet монтує `hostPath` (`/var/lib/ate`, `/dev`, kubelet plugins) і працює від root. Підтверджено: server dry-run пода з `hostPath` у `default` відхилено (`violates PodSecurity "baseline:latest"`) | Мітка `pod-security.kubernetes.io/enforce: privileged` на `ate-system` і на namespace WorkerPool (`default`) |
| Flux-специфіка в releases | `postRenderers` (CA bundle для `atenet-egress`), `dependsOn`, `chartRef` на OCIRepository | `helm upgrade --install oci://...` + той самий патч через `kubectl patch` після установки. Порядок `dependsOn` виконую руками |
| `seed.sh` бере поточний kube-context | Може створити секрети не там | Запускаю з `KUBECONFIG`, де є тільки `admin@homelab`. Потрібен плагін `kubectl ate`. Скрипт ще створить Secret `agentgateway-https` в `agentgateway-system` і ConfigMap `egress-ca-bundle` в `ate-system`: з `ai-gateway-tls` не конфліктує, просто лежатиме без діла. Вирізаю цей блок або видаляю після |
| Hostname-и `*.localtest.me` і gateway `agentgateway-external` | У abox все за agentgateway на localhost з CA з `seed.sh` | Беру `ai-gateway` і `*.talos-aw.home.oydev.me`: сертифікат публічний, тому патч CA bundle для `atenet-egress` (`postRenderers` у `substrate.yaml`) не потрібен. Для UI (Temporal, Cinny, ego) можна і Traefik, як `alwayson` у лабі 2 |

> Перевірено в лабі 4 (2026-12-17): на Cilium з vxlan sandbox-и працюють, `proxy_arp` і `proxy_ndp`
> задані патчем Talos, мітка `privileged` пускає atelet і воркери. `seed.sh` сам ставить `kubectl-ate`.
> Подробиці в [lab-4/README.md](lab-4/README.md).

## Порядок установки Substrate (з шапки `releases/substrate.yaml`)

CRDs -> `substrate-podcert` -> Postgres (`kagent-postgresql`, одна БД для kagent і Substrate) ->
`substrate-atelet` -> `substrate` (control plane і data plane, `atelet.enabled: false`) -> AX.
