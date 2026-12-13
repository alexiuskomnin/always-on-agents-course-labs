# always-on-agents-course-labs

Лаби виконуються в домашньому кластері:

- Kubernetes v1.37.3 (довелось оновитись заради Substrate) на Talos Linux v1.14.7.
- Три ноди у віртуальних машинах на Proxmox VE, кожна одночасно control plane і worker.
- Вхідний трафік приймають Traefik (Ingress) і AgentGateway (Gateway API).
- Кластер і його платформу розгортають Terraform і Flux.
- Усе, що стосується лаб, я застосовую вручну командами `kubectl` і `helm`.
- Телеметрія кластера йде на окремий Raspberry Pi, де працюють бекенди VictoriaMetrics,
  VictoriaLogs і VictoriaTraces.

## Середовище запуску

```mermaid
flowchart LR
    subgraph PVE["Proxmox VE"]
        subgraph TALOS["Talos Kubernetes cluster"]
            direction TB
            subgraph NODES["Nodes · control plane + workers"]
                n0["node-0"]
                n1["node-1"]
                n2["node-2"]
            end
            subgraph PLATFORM["Platform"]
                cilium["Cilium<br/>CNI · LoadBalancer"]
                longhorn["Longhorn<br/>storage"]
                traefik["Traefik<br/>ingress"]
                certm["cert-manager"]
                flux["Flux"]
            end
        end
    end

    subgraph PI1["Raspberry Pi · node01"]
        obs["Observability<br/>Victoria stack (Metrics, Logs, Traces) · Grafana"]
    end

    TALOS -->|"телеметрія"| obs
```
