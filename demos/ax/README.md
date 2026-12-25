# Atelier AX : orchestrer des agents IA sandboxés sur Kubernetes avec google/ax et Agent Substrate

[AX (Agent Executor)](https://github.com/google/ax) est l'orchestrateur open source de Google pour exécuter des agents IA à grande échelle. On y déclare des `Task`, `Workspace` et `Gateway` comme des manifests Kubernetes, et AX les exécute dans des sandboxes isolées, suspendables et reprenables. Il s'appuie sur [Agent Substrate](https://github.com/agent-substrate/substrate), un runtime qui multiplexe un grand nombre d'« acteurs » (sandboxes gVisor) sur un petit nombre de pods Kubernetes préchauffés.

Dans cet atelier, vous installez la pile complète sur un cluster managé, vous manipulez le cycle de vie des sandboxes (création, `ax ssh`, suspend/resume, densité), vous préparez un environnement réutilisable dont le réseau est fermé par défaut, puis vous faites corriger un projet Python par un **agent de code (OpenCode)** qui appelle le **LLM du cloud hôte** via une passerelle interne, sans qu'aucune clé ne soit présente dans la sandbox.

> [!WARNING]
> AX (v0.4.0) est pré-1.0 : son API change d'une version mineure à l'autre. L'atelier épingle toutes les versions dans [versions.env](versions.env).
>
> **État de validation.** La version précédente de l'atelier (AX v0.3.1, Agent Substrate v0.3.0) a été validée de bout en bout le 2026-10-02. La version actuelle (AX v0.4.0, Agent Substrate v1.0.1, 2026-12-25) **n'a pas encore été rejouée sur un cluster**. Ont été vérifiés : les manifests (validateurs d'AX et de Substrate), le rendu de l'installation, les Terraform (`tofu validate`), l'image des sandboxes, et l'exercice 5 avec le vrai runner d'AX dans un conteneur et un faux LLM. Les sorties marquées « indicatif » viennent du code et de la documentation d'AX et de Substrate. Rejouez l'atelier avant de l'animer.

---

## Résumé

- **Niveau** : avancé.
- **Durée cible** : 150 minutes (dont environ 20 minutes de provisionnement et d'installation, à lancer en début de séance).
- **Public** : consultants OCTO (Cloud, DevOps, plateformes IA) et participants Octo Academy à l'aise avec Kubernetes.
- **Environnement cible** : un cluster managé Kubernetes **1.37+** par participant ou binôme. **Scaleway Kapsule** par défaut ; variantes GKE, AKS et EKS fournies, ainsi qu'une **variante locale** (`ax local`, LLM du poste via LM Studio, Ollama ou équivalent), sans aucun compte cloud.

---

## Objectifs pédagogiques

À la fin de cet atelier, les participants sauront :

- expliquer le découpage entre **AX** (API déclarative `Task`/`Workspace`/`Gateway`, état dans PostgreSQL) et **Agent Substrate** (acteurs, workers, snapshots, routage réseau) ;
- installer la pile sur un cluster managé hors GKE, et identifier ce qui, dans l'installation amont, est propre à GKE ;
- piloter le cycle de vie d'une sandbox avec le CLI `ax` (`apply`, `resume`, `get`, `describe`, `ssh`, `suspend`, `delete`) et l'observer côté Substrate avec `kubectl ate` ;
- expliquer ce qui survit à un cycle suspend/resume (les fichiers) et ce qui n'y survit pas (les processus) ;
- préparer un `Workspace` une fois et démarrer des tâches depuis son snapshot ;
- ouvrir la sortie réseau d'une sandbox au plus juste avec une `Gateway`, et y injecter des identifiants que l'agent ne voit jamais.

---

## Concepts manipulés

- **Kubernetes 1.37** : `PodCertificateRequest` et `ClusterTrustBundle` (indispensables à Substrate), DaemonSet, CRD, NetworkPolicy, kustomize (composants).
- **AX** : `Task`, `Workspace`, `Gateway`, atespace, profil, runner (`ax-runner`, PID 1 des sandboxes), lanceur (`ax-launcher`), serveur de métadonnées, `ax ssh`.
- **Agent Substrate** : acteur, `ActorTemplate`, snapshot et tag, `WorkerPool`, worker, `SandboxConfig` (gVisor), atelet, atenet (router d'entrée et passerelle de sortie), fournisseur d'identifiants.
- **Sécurité des agents** : isolation gVisor, identité d'acteur (mTLS), sortie réseau refusée par défaut, secrets hors sandbox.
- **Outillage** : OpenTofu, Docker buildx, `ax`, `kubectl ate`, LiteLLM, OpenCode.

---

## Compatibilité des clouds

Agent Substrate exige les APIs `certificates.k8s.io` `PodCertificateRequest` et `ClusterTrustBundle`, servies par défaut à partir de **Kubernetes 1.37**. Situation au 2026-12-25 :

| Cloud | Kubernetes 1.37 | Terraform | Registre (image des sandboxes) | Snapshots | LLM de l'agent | Statut |
|---|---|---|---|---|---|---|
| **Scaleway Kapsule** | GA | [terraform/scaleway](terraform/scaleway) | Container Registry (public) | Object Storage (S3) | Generative APIs (`qwen3-coder-30b-a3b-instruct`) | ⚠️ à rejouer (validé avec AX v0.3.1) |
| **Google GKE** | GA, canal REGULAR | [terraform/gcp](terraform/gcp) | Artifact Registry | GCS (backend natif) | Vertex AI (`gemini-3.8-flash`) | ⚠️ `tofu validate` uniquement |
| **Azure AKS** | GA | [terraform/azure](terraform/azure) | ACR (lecture anonyme) | rustfs dans le cluster | Azure OpenAI (`gpt-5.1`) | ⚠️ `tofu validate` uniquement |
| **AWS EKS** | GA depuis octobre 2026 | [terraform/aws](terraform/aws) | ECR Public | S3 (EKS Pod Identity) | Bedrock (`anthropic.claude-opus-5-5`) | ⚠️ `tofu validate` uniquement |
| **Local (`ax local`)** | kind 1.36 préconfiguré par AX | [local](local) (scripts, sans Terraform) | registre local (`localhost:5001`) | rustfs (installé par AX) | LLM du poste (LM Studio, Ollama...) | ⚠️ scripts testés sans cluster |

Pourquoi ces différences :

- **Registre** : atelet (l'agent de nœud de Substrate) tire lui-même l'image des sandboxes. Sur GKE, il réutilise le plugin d'identifiants du kubelet. Ailleurs, les chemins de ce plugin changent d'un fournisseur à l'autre : pour rester simple, l'atelier place l'image dans un dépôt **lisible anonymement**. Elle ne contient aucun secret.
- **Snapshots** : l'installation amont écrit dans GCS. Hors GKE, le composant [platform/substrate/non-gke](platform/substrate/non-gke) bascule Substrate sur n'importe quel stockage compatible S3. Azure n'ayant pas d'API S3, un rustfs est déployé dans le cluster.
- **Noyau des nœuds** : Substrate attend Linux 6.8 ou plus (OverlayFS `lowerdir+`). [scripts/10-install-substrate.sh](scripts/10-install-substrate.sh) le signale si ce n'est pas le cas.
- **EKS** n'autorise pas l'activation des APIs bêta : la 1.36 est donc exclue, et la validation de la variable `kubernetes_version` impose la 1.37.

Chaque Terraform produit le même fichier `demos/ax/workshop.env` (voir [terraform/workshop.env.tftpl](terraform/workshop.env.tftpl)) : les scripts et le reste de l'atelier sont identiques sur les 4 clouds. La variante locale produit ce même fichier avec [local/up.sh](local/up.sh).

---

## Architecture cible

```mermaid
flowchart LR
    Dev["Participant<br/>CLI ax / kubectl ate"]

    subgraph Cluster ["Cluster Kubernetes 1.37"]
        subgraph AXsys ["ax-system"]
            Server["ax-server<br/>(API gRPC + réconciliation)"]
            PG[("PostgreSQL<br/>tâches, workspaces, gateways")]
        end
        subgraph ATEsys ["ate-system (Agent Substrate)"]
            API["ate-api-server<br/>+ PostgreSQL"]
            Atelet["atelet<br/>(DaemonSet)"]
            Router["atenet-router<br/>(entrée)"]
            Egress["atenet-egress<br/>(sortie, règles de la Gateway)"]
            Cred["k8s-credential-provider"]
        end
        subgraph Workers ["ax-workers (WorkerPool)"]
            W1["pod worker gVisor<br/>sandbox A, sandbox B..."]
            W2["pod worker gVisor<br/>sandbox C..."]
        end
        subgraph LLMns ["llm-gateway"]
            LLM["LiteLLM"]
            Key["Secret<br/>clé d'accès"]
        end
    end

    Store[("Stockage objet<br/>snapshots")]
    Provider["LLM du cloud hôte<br/>Scaleway / Vertex / Azure OpenAI / Bedrock"]

    Dev -->|apply, resume| Server
    Server <--> PG
    Server -->|ActorTemplate, acteur, politique de sortie| API
    API --> Atelet --> W1 & W2
    Dev -->|ax ssh via tunnel| Router --> W1
    W1 -->|toute sortie TCP| Egress
    Egress -->|lit la clé| Cred --> Key
    Egress -->|HTTP autorisé + clé injectée| LLM --> Provider
    Atelet -->|suspend / resume| Store
```

Points clés :

- **AX ne crée aucun pod.** `ax-server` traduit le profil d'une Task (image et limites) en `ActorTemplate`, puis crée un acteur. Substrate place l'acteur sur un **worker déjà démarré** : c'est ce qui rend la création et la reprise rapides.
- **Un worker héberge plusieurs sandboxes.** Le `WorkerPool` fixe le nombre de pods et leur capacité ; les acteurs y sont empaquetés selon leurs limites.
- **Une sandbox n'a pas de réseau par défaut.** Toute sortie passe par `atenet-egress`, qui n'autorise que ce que déclare la `Gateway` de la Task. Même le DNS ne répond que pour les hôtes autorisés.
- **Les clés ne quittent pas le cluster, ni n'entrent dans la sandbox.** La clé du fournisseur reste dans `llm-gateway`. La clé d'accès à LiteLLM est ajoutée aux requêtes par la passerelle de sortie.

### Ce qui change par rapport à AX v0.3.1

| AX v0.3.1 | AX v0.4.0 |
|---|---|
| Redis et `ax-controller` | `ax-server` seul, avec PostgreSQL |
| Images à construire avec ko | Images publiées, déployées par `ax install` |
| Runner d'AX compilé dans chaque image d'agent | Runner monté par AX dans la sandbox : l'image ne contient que l'agent |
| `spec.image`, `spec.command`, `spec.workspaces[]` | `spec.profile.image`, `spec.commands`, `spec.workspace` |
| `spec.resources` ignoré par le placement | `spec.profile.resources.limits` transmis à Substrate |
| Task démarrée dès `ax apply` | Task créée **suspendue** : `ax resume task <nom>` la démarre |
| `EgressPolicy` à créer à la main avec `kubectl ate` | Ressource `Gateway`, avec injection d'identifiants |
| Clonage du Workspace impossible (réseau ouvert trop tard) | Workspace préparé une fois, puis restauré depuis un snapshot |
| Tasks modifiables | Tasks et Workspaces **immuables** : supprimer et recréer |

Il n'y a pas de migration possible depuis une installation existante : Substrate ne prend pas en charge la mise à niveau d'une version 0.x vers la 1.0. Repartez d'un cluster vierge.

---

## Prérequis

### Outils locaux

```bash
tofu version               # OpenTofu 1.6+ (ou terraform)
kubectl version --client   # 1.37+ recommandé
go version                 # Go 1.27+ : installeur de Substrate (clouds seulement)
docker buildx version      # image des sandboxes
curl --version | head -1; git --version; perl -v | head -2; openssl version
```

- `ax` et `kubectl-ate` sont téléchargés par les scripts depuis les releases GitHub, à la version épinglée, avec vérification de leur somme SHA-256. Ils vont dans `~/.ax/bin`, que `source workshop.env` ajoute au `PATH`.
- Sur un Mac ARM, l'image des sandboxes (amd64) se construit **sans émulation** : toutes les étapes lourdes du [Dockerfile](images/agent-runner/Dockerfile) tournent sur l'architecture de la machine.

### Accès cloud

**Scaleway (par défaut)** : une clé API avec les droits Kubernetes, Container Registry, Object Storage, IAM et Generative APIs sur un projet.

```bash
cp terraform/scaleway/.envrc.example terraform/scaleway/.envrc   # puis renseignez les valeurs
source terraform/scaleway/.envrc
```

Variantes : `aws sso login` (ou un profil) pour AWS ; `gcloud auth application-default login` et `export TF_VAR_project_id=...` pour GCP ; `az login` et `export ARM_SUBSCRIPTION_ID=...` pour Azure.

### Variante locale : `ax local`

Aucun accès cloud n'est nécessaire. Depuis la v0.4.0, AX fournit son propre environnement local : `ax local start` crée un cluster kind et y installe Substrate, un stockage S3, un WorkerPool et AX. Il faut :

- un **Docker « rootful »** démarré (Docker Desktop, OrbStack, Colima, ou Docker sous Linux), sur un noyau Linux 6.8 ou plus. AX demande au moins 4 Gio de mémoire ; prévoyez-en 8 pour les exercices de densité et d'agent, et environ 15 Gio de disque ;
- un **serveur LLM local** compatible OpenAI (LM Studio, Ollama, llama.cpp...), avec la mémoire nécessaire au modèle en plus.

Avec Colima, un profil sans Kubernetes suffit :

```bash
colima start --cpu 4 --memory 8 --disk 60 --vm-type vz --mount-type virtiofs
```

**LLM** : il tourne sur le poste, hors du cluster, pour profiter du GPU. Le modèle doit :

- **savoir appeler des outils** (OpenCode en dépend) ;
- être chargé avec un **contexte d'au moins 32 000 tokens** : le prompt système d'OpenCode dépasse les 4 096 à 8 192 tokens que LM Studio et Ollama allouent souvent par défaut. Avec un contexte trop court, l'agent tourne en boucle (il relance les tests sans jamais modifier le code). Sous LM Studio : `lms load <modèle> --context-length 32768`, puis vérifiez la colonne `CONTEXT` de `lms ps`. Sous Ollama : `OLLAMA_CONTEXT_LENGTH=32768 ollama serve`.

Notez l'URL du serveur vue depuis le poste (`http://127.0.0.1:1234` pour LM Studio, `http://127.0.0.1:11434` pour Ollama), l'identifiant du modèle (`curl <url>/v1/models`) et, si le serveur en exige un, son jeton d'API.

---

## Déroulé

Toutes les commandes se lancent depuis `demos/ax/`.

### Étape 0 : Provisionner l'infrastructure (≈ 8 min)

```bash
cd terraform/scaleway   # ou aws, gcp, azure
tofu init
tofu apply
cd ../..
source workshop.env      # exporte KUBECONFIG, AGENT_IMAGE_REPO, LLM_*...
kubectl get nodes
```

Résultat attendu (Kapsule) :

```text
NAME                                             STATUS   ROLES    AGE   VERSION
scw-ax-workshop-ax-workers-233472a4f35c42569a9   Ready    <none>   4m    v1.37.0
scw-ax-workshop-ax-workers-d0a7b9e37fc646d8afe   Ready    <none>   4m    v1.37.0
```

Authentifiez Docker auprès du registre de session, avec la commande fournie par le Terraform :

```bash
eval "$(tofu -chdir=terraform/scaleway output -raw registry_login)"
```

Vérifiez que le cluster sert les APIs dont Substrate a besoin :

```bash
kubectl api-resources --api-group=certificates.k8s.io
```

```text
NAME                         SHORTNAMES   APIVERSION               NAMESPACED   KIND
certificatesigningrequests   csr          certificates.k8s.io/v1   false        CertificateSigningRequest
clustertrustbundles                       certificates.k8s.io/v1   false        ClusterTrustBundle
podcertificaterequests                    certificates.k8s.io/v1   true         PodCertificateRequest
```

> Le Terraform crée aussi une **application IAM dédiée** (Object Storage + Generative APIs) : c'est sa clé, et non la vôtre, qui est remise au cluster.

#### Variante locale (≈ 5 min ; remplace les étapes 0 à 2)

Indiquez le serveur LLM du poste (exemple avec LM Studio ; `LOCAL_LLM_API_KEY` est facultatif) :

```bash
LOCAL_LLM_URL=http://127.0.0.1:1234 \
LOCAL_LLM_MODEL=<identifiant-du-modèle> \
LOCAL_LLM_API_KEY=<jeton-si-requis> \
  ./local/up.sh
source workshop.env      # exporte KUBECONFIG, AGENT_IMAGE_REPO, LLM_*...
ax local status
```

Le script ([local/up.sh](local/up.sh)) :

1. vérifie que le serveur LLM répond et connaît le modèle ;
2. démarre un **registre local** sans TLS, réservé au poste (`kind-registry`, sur `localhost:5001`). Ce nom est celui que l'atelet installé par `ax local` interroge à la place de `localhost` ;
3. installe `ax` et `kubectl-ate`, puis lance `ax local start --workers 3`, avec un kubeconfig dédié (`~/.kube/kubeconfig-ax-local`) : votre contexte courant ne change pas ;
4. génère `workshop.env`. Le LLM du poste est joint depuis le cluster via `host.docker.internal` (macOS) ou la passerelle du réseau Docker `kind` (Linux ; le serveur LLM doit alors écouter au-delà de `127.0.0.1`). `LOCAL_LLM_HOST` permet d'imposer une autre adresse.

Les valeurs `LOCAL_LLM_*` sont conservées dans `workshop.env` : relancer `./local/up.sh` (après un redémarrage de Docker, par exemple) ne demande pas de les repréciser.

Substrate et AX sont déjà installés : lisez les étapes 1 et 2 sans lancer leurs scripts, puis passez à l'étape 3.

### Étape 1 : Installer Agent Substrate (≈ 5 min)

```bash
./scripts/10-install-substrate.sh
```

L'installeur officiel (`cmd/ate-setup`) est lancé depuis le tag épinglé, avec les **images publiées** par la release : rien n'est construit. Le script ([scripts/10-install-substrate.sh](scripts/10-install-substrate.sh)) :

1. vérifie la version de Kubernetes, les APIs de certificats et le noyau des nœuds ;
2. greffe le composant kustomize [platform/substrate/non-gke](platform/substrate/non-gke) sur l'overlay de Substrate (sauf sur GKE) : snapshots S3, pas de plugin d'identifiants de registre, pas de `PodMonitoring` (CRD propre à Google Managed Prometheus) ;
3. crée le Secret `ate-snapshot-storage` (accès S3) ;
4. lance `ate-setup deploy ate-system` avec un **document de configuration** versionné, [platform/substrate/substrate-install.yaml](platform/substrate/substrate-install.yaml) ;
5. crée le `WorkerPool` [ax-workers](platform/substrate/workerpool.yaml) (3 pods gVisor) et installe le plugin `kubectl-ate`.

Lisez le document de configuration. Trois choix comptent pour la suite :

- `dataplane: envoy` et `credentialProvider` : la passerelle de sortie sait filtrer le HTTPS requête par requête et injecter des identifiants (exercice 5) ;
- `bootstrapOwners` et `ingressAllowedSPIFFEIDs` : les droits d'`ax-server` sur Substrate sont **déclarés**. `ax install` sait aussi les ajouter, mais en modifiant les Deployments : une réinstallation de Substrate les effacerait ;
- `snapshotLocation` : l'emplacement des snapshots se règle une fois pour tout le cluster.

Observez ce qui a été installé :

```bash
kubectl -n ate-system get pods
kubectl get clustertrustbundles        # les autorités de confiance des certificats de pods
kubectl get workerpools -A
kubectl ate get workers
```

Indicatif :

```text
NAME                                   POOL         STATE                 ACTORS   CPU(MILLICORES)   MEMORY   POD                                      AGE
7e12115e-3aa4-4118-95d6-db2dd78771ad   ax-workers   WORKER_STATE_ACTIVE   ...      ...               ...      ax-workers/ax-workers-7f8cd69845-885lv   30s
...
```

À retenir :

- Les **workers** sont des pods ordinaires qui attendent des acteurs. Les acteurs, templates et workers ne sont **pas** des objets Kubernetes : ils vivent dans PostgreSQL et se lisent avec `kubectl ate`. `WorkerPool` et `SandboxConfig`, eux, sont des CRD.
- Chaque composant obtient un certificat via un `PodCertificateRequest` signé par `podcertificate-controller` : c'est la raison du prérequis Kubernetes 1.37.
- `ate-system` refuse par défaut tout trafic entrant (NetworkPolicy) : c'est pourquoi [rustfs.yaml](platform/substrate/rustfs.yaml) ouvre explicitement son port.
- Les journaux de Substrate signalent régulièrement l'échec de l'export OpenTelemetry : l'installation amont pointe vers le collecteur géré de GKE. Ces avertissements sont sans conséquence ici (l'option `otlpEndpoint` permet d'indiquer le vôtre).

### Étape 2 : Installer AX (≈ 2 min)

```bash
./scripts/20-install-ax.sh
ax version
ax ctx
```

```text
ax version v0.4.0 (API v1alpha1)
```

Le script installe le CLI de la release, puis lance `ax install` : `ax-server` et sa base PostgreSQL sont déployés dans `ax-system`, avec des images épinglées par digest. Une StorageClass par défaut est nécessaire (volume de 10 Gio).

Le CLI `ax` suit votre contexte Kubernetes et ouvre lui-même un tunnel vers `ax-server` : aucun Ingress n'est nécessaire.

> `ax-server` n'a **ni authentification ni autorisation** : quiconque l'atteint peut créer des Tasks. Ne l'exposez pas (voir le débrief).

### Étape 3 : Construire l'image des sandboxes (≈ 5 min)

```bash
./scripts/30-build-agent-image.sh
```

L'[image](images/agent-runner/Dockerfile) contient l'agent OpenCode configuré sur la passerelle LLM ([opencode.json](images/agent-runner/opencode.json)), son [lanceur](images/agent-runner/ax-launcher), ripgrep, Python et pytest. Elle ne contient **rien d'AX** : le runner (PID 1 de chaque sandbox) est monté par AX depuis son propre volume. On peut donc mettre à jour AX sans reconstruire les images d'agents.

ripgrep est embarqué parce qu'OpenCode le télécharge sinon au premier appel de ses outils de recherche, et que l'extraction de l'archive échoue dans gVisor.

> **Les images doivent être épinglées par digest.** Substrate refuse une image désignée par un simple tag : un snapshot doit rester reproductible. [scripts/render.sh](scripts/render.sh) résout donc le digest et l'injecte dans les manifests des exercices.

### Exercice 1 : Première Task (≈ 15 min)

Une [Task](tasks/01-hello.yaml) décrit une sandbox : un profil (image et limites), une commande, des variables d'environnement.

```bash
./scripts/render.sh tasks/01-hello.yaml | ax apply -f -
ax get tasks
```

Indicatif :

```text
NAME    ATESPACE   STATE       ACTOR   AGE
hello   default    Suspended   hello   5s
```

**Une Task est créée suspendue.** Rien ne s'exécute tant qu'elle n'est pas reprise :

```bash
ax resume task hello
ax describe task hello
```

La section `Conditions` doit afficher `WorkspaceReady` et `Ready` à `True`. Entrez dans la sandbox (la Task déclare `debug: true`, qui active les « guest services ») :

```bash
ax ssh hello -- cat /workspace/hello.txt
ax ssh hello -- ps -o pid,comm
ax ssh hello -- sh -c 'curl -s http://127.0.0.1:8099/metadata/v1alpha1/ax/task | head -8'
```

Indicatif :

```text
Linux ... 4.19.0-gvisor ... x86_64 GNU/Linux
GREETING=Bonjour depuis une sandbox AX
    PID COMMAND
      1 ax-runner
     18 sh
```

Puis regardez la même chose côté Substrate :

```bash
kubectl ate get actors -a default
kubectl ate get actor-templates -a default
kubectl get pods -A -l ate.dev/worker-pool
```

À observer :

- le noyau `gvisor` : la commande s'exécute dans **gVisor**, un noyau applicatif qui intercepte les appels système, et non directement sur le noyau du nœud ;
- `ax-runner` en PID 1 : il prépare le Workspace, sert les métadonnées en local, lance la commande et **reste vivant après sa fin** ;
- un `ActorTemplate` `ax-<empreinte>`, dérivé du profil et partagé par toutes les Tasks de même profil, puis un acteur `hello` placé sur un worker existant : **aucun nouveau pod**.

Essayez enfin de modifier la Task (par exemple la valeur de `GREETING`) et de l'appliquer à nouveau : AX refuse, car une Task est **immuable**. Il faut la supprimer et la recréer.

### Exercice 2 : Workspace, snapshot et réseau fermé (≈ 25 min)

Un `Workspace` décrit l'environnement de départ d'un agent : dépôts Git, commandes d'installation, serveurs MCP. AX le prépare **une seule fois**, dans une sandbox temporaire, puis en garde un snapshot. [Déclarez-en un](tasks/02-workspace-no-gateway.yaml) qui clone `chalk` :

```bash
./scripts/render.sh tasks/02-workspace-no-gateway.yaml | ax apply -f -
ax get workspaces
ax describe workspace chalk
```

`ax apply` ne rend la main qu'une fois la préparation terminée, et elle **échoue**. Dans la description, la phase est `Failed` et `Last Error` contient :

```text
cloning https://github.com/chalk/chalk.git (ref main): git fetch: exit status 128
```

Menez l'enquête depuis la sandbox `hello`, qui n'a pas non plus de Gateway :

```bash
ax ssh hello -- curl -sS -m 10 https://github.com
```

```text
curl: (6) Could not resolve host: github.com
```

Le nom ne se résout même pas : **sans `Gateway`, une sandbox n'a aucun accès au réseau**. Et comme la préparation est une sandbox comme une autre, elle a besoin de sa propre Gateway.

La [version corrigée](tasks/02-workspace.yaml) ajoute une `Gateway` limitée à `github.com`, la référence dans `spec.setup.gateway` du Workspace, et déclare une Task `explorer`. Un Workspace étant immuable, supprimez d'abord celui qui a échoué :

```bash
ax delete workspace chalk
./scripts/render.sh tasks/02-workspace.yaml | ax apply -f -
ax describe workspace chalk
kubectl ate get tags -a default
ax resume task explorer
ax describe task explorer
ax ssh explorer -- sh -c 'ls /workspace/chalk; cat /workspace/explorer.txt'
```

À observer :

- le Workspace passe en `Ready`, avec les conditions `SetupComplete` et `SnapshotReady` ;
- la Task affiche `Workspace seeded from snapshot tag ...` : elle n'a **pas recloné** le dépôt, elle est partie du snapshot. Dix Tasks liées à ce Workspace le partageraient. Cela suppose que la Task ait le même profil que le Workspace (ici elle en hérite) ; sinon, la préparation est rejouée ;
- la Gateway du Workspace ne profite qu'à la préparation. La Task, elle, n'a toujours pas de réseau :

  ```bash
  ax ssh explorer -- curl -sS -m 10 https://github.com     # Could not resolve host
  ```

> **Bonne pratique** : donnez le réseau large à la préparation, contrôlée par vous, et le strict minimum à la Task, où un agent exécute du code non maîtrisé.

> Dans une session `ax ssh`, vous êtes `root`, alors que les commandes de la Task tournent sous l'UID 1000. `git` refuse donc d'opérer sur `/workspace/chalk` depuis `ax ssh` (`dubious ownership`) : c'est pourquoi `git log` est lancé par la Task.

### Exercice 3 : Suspend et resume (≈ 15 min)

Écrivez deux fichiers, l'un dans `/workspace`, l'autre ailleurs, lancez un processus, puis suspendez la sandbox :

```bash
ax ssh hello -- sh -c 'date > /workspace/memo.txt; echo trace > /opt/trace.txt; nohup sleep 1000 >/dev/null 2>&1 &'
ax ssh hello -- ps -o pid,comm
ax suspend task hello
ax get tasks
kubectl ate get actors -a default
kubectl ate get workers
```

L'acteur est `ACTOR_STATE_SUSPENDED`, sans worker. Son état est dans le stockage objet. Pour le voir avec la CLI AWS sur Scaleway :

```bash
AWS_ACCESS_KEY_ID=$S3_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY=$S3_SECRET_ACCESS_KEY \
  aws s3 ls --recursive --endpoint-url "$S3_ENDPOINT" --region "$S3_REGION" "s3://${SNAPSHOT_LOCATION#gs://}/"
```

Avec rustfs (Azure, variante locale), le stockage n'est joignable que depuis le cluster : ouvrez un tunnel, puis remplacez l'endpoint.

```bash
kubectl -n ate-system port-forward svc/rustfs 9000:9000 &
AWS_ACCESS_KEY_ID=$S3_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY=$S3_SECRET_ACCESS_KEY \
  aws s3 ls --recursive --endpoint-url http://localhost:9000 --region "$S3_REGION" "s3://${SNAPSHOT_LOCATION#gs://}/"
kill %1
```

Reprenez la Task et comparez :

```bash
ax resume task hello
ax ssh hello -- sh -c 'cat /workspace/memo.txt /opt/trace.txt; ps -o pid,comm; cat /workspace/demarrages.txt'
```

À observer :

- les **deux fichiers** ont survécu : le snapshot couvre tout le système de fichiers de la sandbox, `/workspace` compris ;
- le `sleep` a disparu : la mémoire et les processus ne sont pas conservés ;
- `demarrages.txt` compte **deux lignes** : la commande d'une Task est **relancée à chaque reprise**. Elle doit donc être idempotente. Le lanceur d'un agent (exercice 5) se comporte autrement : une fois son objectif atteint, il n'est pas relancé.

### Exercice 4 : Densité (≈ 10 min)

[Quatre Tasks](tasks/03-density.yaml) de même profil (250m, 256 Mi) :

```bash
./scripts/render.sh tasks/03-density.yaml | ax apply -f -
for i in 1 2 3 4; do ax resume task density-$i; done
ax get tasks
kubectl ate get workers
kubectl ate top workers
kubectl get pods -A -l ate.dev/worker-pool
```

Six sandboxes tournent sur **trois pods**. Les agents passent l'essentiel de leur temps à attendre (un LLM, un humain, un outil) : Substrate les empaquette sur des workers chauds et permet de les suspendre quand ils sont inactifs, au lieu d'immobiliser un pod par agent.

Regardez les colonnes `CPU` et `MEMORY` de `kubectl ate get workers` : les limites du profil sont déduites de la capacité du worker (2 CPU et 3 Gio dans [workerpool.yaml](platform/substrate/workerpool.yaml)). Quand plus aucun worker n'a la place demandée, la reprise échoue : il faut suspendre une Task ou agrandir le pool. Dans la variante locale, les workers créés par `ax local` n'ont pas de limite, et le placement n'est donc jamais bloqué.

```bash
for i in 1 2 3 4; do ax delete task density-$i; done
```

### Exercice 5 : Un agent de code, sans clé et presque sans réseau (≈ 25 min)

Déployez la passerelle LLM, configurée pour le fournisseur du cloud hôte ([platform/llm-gateway](platform/llm-gateway)) :

```bash
./scripts/40-install-llm-gateway.sh
kubectl -n llm-gateway exec deploy/litellm -- python -c "
import json,os,urllib.request
req=urllib.request.Request('http://localhost:4000/v1/chat/completions',
  headers={'Content-Type':'application/json','Authorization':'Bearer '+os.environ['LITELLM_MASTER_KEY']},
  data=json.dumps({'model':'workshop-model','messages':[{'role':'user','content':'Réponds juste : bonjour'}]}).encode())
print(json.load(urllib.request.urlopen(req))['choices'][0]['message']['content'])"
```

Le script génère une **clé d'accès à la passerelle**, dans le Secret `llm-gateway-access`, et autorise le fournisseur d'identifiants de Substrate à la lire pour l'atespace `default` ([credential-namespace-policy.yaml](platform/substrate/credential-namespace-policy.yaml)). Deux verrous s'ajoutent : le namespace doit être listé, et le Secret doit porter le label `ax.io/credential=true`.

Lisez [tasks/04-agent.yaml](tasks/04-agent.yaml), puis lancez l'agent :

```bash
./scripts/render.sh tasks/04-agent.yaml | ax apply -f -
ax resume task agent-kata
ax ssh agent-kata -- tail -f /workspace/agent.log    # Ctrl+C pour sortir
```

Le Workspace `kata` clone le [kata](kata) (un module Python avec 5 tests en échec). La Task a un `goal` et pas de commande : le runner lance alors `/usr/local/bin/ax-launcher`, le [lanceur](images/agent-runner/ax-launcher) de l'image, qui lit l'objectif et sa configuration dans des fichiers fournis par AX.

Extrait indicatif :

```text
[10:44:28] vérification avant l'agent
.FFFFF                                                                   [100%]
5 failed, 1 passed in 0.02s
[10:44:30] lancement de l'agent
...
[10:44:47] vérification après l'agent
......                                                                   [100%]
6 passed in 0.01s
[10:44:47] code de sortie : 0
```

Vérifiez la promesse de sécurité :

```bash
# Aucune clé dans la sandbox (GPG_KEY est une empreinte publique de l'image Python)
ax ssh agent-kata -- sh -c 'env | grep -iE "key|token|secret|llm"'
ax ssh agent-kata -- cat /etc/opencode/opencode.json

# La passerelle LLM refuse une requête sans en-tête, et accepte... une fausse clé
URL=http://litellm.llm-gateway.svc.cluster.local:4000/v1/models
ax ssh agent-kata -- curl -s -o /dev/null -w '%{http_code}\n' $URL
ax ssh agent-kata -- curl -s -o /dev/null -w '%{http_code}\n' -H 'Authorization: Bearer nimporte-quoi' $URL

# Tout le reste est fermé
ax ssh agent-kata -- curl -sS -m 10 https://github.com
ax ssh agent-kata -- curl -sS -m 10 https://example.com

# Les règles effectives, côté Substrate
kubectl ate get egress-policy agent-kata -a default -o yaml
```

À observer :

- la fausse clé fonctionne (`200`) parce que `atenet-egress` **remplace** l'en-tête `Authorization` par la vraie valeur, lue dans le Secret. Il ne l'ajoute pas s'il est absent : la première requête est donc refusée par LiteLLM ;
- l'agent peut *utiliser* la passerelle LLM, mais ne peut pas en *voler* la clé ;
- `github.com`, accessible pendant la préparation, ne l'est plus pour l'agent. `registry.npmjs.org` et `models.opencode.ai` le sont, car OpenCode y charge son adaptateur de fournisseur et son catalogue de modèles ;
- le HTTPS est filtré **requête par requête** : la passerelle termine le TLS avec une autorité interne au cluster, à laquelle le runner fait confiance dans la sandbox (`SSL_CERT_FILE`, `NODE_EXTRA_CA_CERTS`...).

> La règle LiteLLM est en HTTP : la clé injectée circule **en clair** entre `atenet-egress` et LiteLLM, à l'intérieur du cluster. C'est acceptable pour un atelier. En production, servez LiteLLM en HTTPS et utilisez une règle `https`.

---

## Validation

```bash
kubectl -n ate-system get pods                 # tous Running
kubectl -n ax-system get pods                  # ax-server et ax-postgres Running
kubectl ate get workers                        # 3 workers WORKER_STATE_ACTIVE
ax get tasks                                   # hello, explorer, agent-kata en Running
ax ssh agent-kata -- tail -3 /workspace/agent.log
```

Critères de réussite :

- la Task `hello` a retrouvé `/workspace/memo.txt` et `/opt/trace.txt` après un cycle suspend/resume, et `demarrages.txt` compte une ligne par démarrage ;
- l'échec du premier Workspace est expliqué : pas de Gateway, donc pas de réseau ;
- `explorer` est partie du snapshot du Workspace, sans accès à GitHub ;
- `agent-kata` termine avec `6 passed` et `code de sortie : 0`, sans clé dans son environnement ni accès à `example.com`.

---

## Questions de débrief

- Pourquoi AX garde-t-il ses tâches dans PostgreSQL plutôt que dans des CRD ? Que gagne-t-on, que perd-on (RBAC, `kubectl get`, GitOps) ?
- Pourquoi rendre les Tasks et les Workspaces immuables ? Qu'est-ce que cela change pour un usage GitOps ?
- Le snapshot d'une Task conserve les fichiers mais pas les processus. Comment écrire un agent qui reprend correctement son travail ?
- Pourquoi Substrate exige-t-il des images épinglées par digest ?
- La sandbox ne détient aucune clé, mais elle peut appeler le LLM autant qu'elle veut. Quels contrôles ajouter en production (budgets et clés virtuelles LiteLLM, une clé par équipe) ?
- `registry.npmjs.org` est autorisé : quel risque d'exfiltration reste-t-il ? Comment s'en passer (adaptateur embarqué dans l'image, miroir interne) ?
- Dans cette installation, le fournisseur d'identifiants peut lire les Secrets de tout le cluster et applique lui-même la politique de namespaces. Que faudrait-il restreindre en production ?
- `ax-server` n'a ni authentification ni autorisation, les atespaces ne sont pas une frontière d'isolation entre équipes, et `debug: true` permet d'exécuter n'importe quoi dans une sandbox ([SECURITY.md](https://github.com/google/ax/blob/v0.4.0/SECURITY.md)). Que faudrait-il avant un usage multi-équipes ?

---

## Nettoyage

Supprimez les Tasks, puis les Workspaces, puis les Gateways : AX refuse de supprimer un Workspace ou une Gateway encore utilisés.

```bash
for t in hello explorer agent-kata; do ax delete task "$t"; done
for w in chalk kata; do ax delete workspace "$w"; done
for g in github kata-setup agent-kata; do ax delete gateway "$g"; done
```

Puis supprimez l'infrastructure :

```bash
cd terraform/scaleway   # ou aws, gcp, azure
tofu destroy
```

`tofu destroy` supprime le cluster, le registre, le bucket de snapshots (avec son contenu), l'application IAM et sa clé, ainsi que les fichiers locaux générés (`~/.kube/kubeconfig-ax-workshop`, `demos/ax/workshop.env`).

> Les bases PostgreSQL d'AX et de Substrate utilisent des volumes persistants : vérifiez dans la console du fournisseur qu'aucun disque ne subsiste après la destruction du cluster.

**Variante locale** : remplacez `tofu destroy` par

```bash
./local/down.sh
```

Le script ([local/down.sh](local/down.sh)) supprime le cluster `ax-local`, le registre local et ses images, `~/.kube/kubeconfig-ax-local` et `workshop.env`. Si le registre `kind-registry` contient d'autres images que celle de l'atelier, il est conservé. Les binaires de `~/.ax/bin` restent en place. Pour une simple pause, `ax local stop` arrête le cluster sans rien perdre.

Coûts : sur Kapsule, compter environ 0,25 €/h pour deux nœuds PRO2-XS, plus quelques centimes d'inférence et de stockage. Sur GKE, AKS et EKS, le plan de contrôle et la passerelle NAT (AWS) sont facturés en plus : ne laissez pas l'environnement tourner après la séance.

Le répertoire `.work/` (clone de Substrate, manifests résolus) peut être supprimé sans risque.

---

## Pour aller plus loin

- **Votre propre agent** : écrivez un lanceur pour un autre agent de code. Le contrat (`AX_GOAL_FILE`, `AX_CONFIG_FILE`, `AX_OUTPUT_FILE`) est décrit dans [docs/runner.md](https://github.com/google/ax/blob/v0.4.0/docs/runner.md).
- **Changer de cluster** : `ax promote task <nom> --to <contexte>` transfère une Task vers un autre cluster, par exemple du poste vers le cloud.
- **Injection en HTTPS** : ajoutez une règle `https` avec `replaceHeaders` pour donner à l'agent un accès GitHub en lecture, sans lui remettre le jeton.
- **Micro-VM** : Substrate sait aussi exécuter les acteurs dans des micro-VM (Cloud Hypervisor), sur des nœuds avec virtualisation imbriquée.
- **kagent** : le framework d'agents CNCF [kagent](https://github.com/kagent-dev/kagent) s'appuie aussi sur Agent Substrate.
- **Autres ateliers** : [Crossplane](../crossplane/README.md) et [Kratix](../kratix/README.md) pour construire la plateforme qui fournirait ces environnements d'agents en libre-service.

---

## Notes pour l'animateur

### Avant la séance

- **Rejouez l'atelier complet** sur le fournisseur choisi : la version actuelle n'a pas encore été validée sur un cluster (voir l'avertissement en tête).
- Lancez `tofu apply` puis les étapes 1 à 3 **en début de séance** (ou la veille). Pendant ce temps, présentez l'architecture et les concepts.
- Vérifiez la disponibilité de Kubernetes 1.37 chez le fournisseur (`scw k8s version list`, `gcloud container get-server-config`, `az aks get-versions`, `aws eks describe-cluster-versions`). Sur GKE, visez au moins `1.37.2-gke.1325000`, qui corrige des pertes de connexions TCP.
- Après la fusion de l'atelier, le kata est cloné depuis `main`. Pour tester une branche : `KATA_BRANCH=<branche> ./scripts/render.sh tasks/04-agent.yaml | ax apply -f -`.
- **Variante locale** : faites lancer `./local/up.sh` et l'étape 3 avant la séance (téléchargement des images). Vérifiez l'espace disque, et que le modèle est chargé avec un contexte d'au moins 32 000 tokens.

### Temps indicatifs

Mesurés avec la version **précédente** de l'atelier (AX v0.3.1), à remesurer. Les étapes 1 et 2 devraient être plus courtes, puisqu'elles ne construisent plus d'images.

| Étape | Kapsule, 2 × PRO2-XS | Local, Mac M1 Pro |
|---|---|---|
| `tofu apply` | 6 à 8 min | sans objet |
| Image des sandboxes | ≈ 5 min | ≈ 6 min |
| Création d'une Task jusqu'à `Ready` | ≈ 12 s | ≈ 6 s |
| Suspend / resume | ≈ 3 s chacun | ≈ 1 s chacun |
| Exécution de l'agent sur le kata | ≈ 30 s | ≈ 3 min 20 s |

La durée de l'agent dépend surtout du modèle et, en local, de sa longueur de contexte.

### Erreurs fréquentes

- **La Task reste `Suspended`** : c'est l'état initial. Lancez `ax resume task <nom>`.
- **`already exists and is immutable`** : une Task ou un Workspace ne se modifie pas. Supprimez-le, puis recréez-le.
- **`failed setup (...); delete and recreate it`** : la préparation du Workspace a échoué. La cause est dans `ax describe workspace <nom>`.
- **Refus d'une image sans digest** : manifest appliqué sans `scripts/render.sh`, ou image non poussée. Lancez `./scripts/30-build-agent-image.sh`.
- **`Could not resolve host` dans une sandbox** : l'hôte n'est dans aucune règle de la Gateway, ou la Task n'a pas de Gateway. Les règles sont copiées à la création de la Task : après une modification, réappliquez la Gateway, puis supprimez et recréez la Task. Les refus HTTP apparaissent dans `kubectl -n ate-system logs deploy/atenet-egress --all-containers`.
- **LiteLLM refuse les requêtes de l'agent** : identifiant non injecté. Vérifiez le label du Secret `llm-gateway-access` et relancez `./scripts/40-install-llm-gateway.sh` (le fournisseur d'identifiants ne lit sa politique qu'au démarrage). Après une réinstallation de Substrate (script 10), relancez les scripts 20 et 40 dans cet ordre.
- **`dubious ownership`** avec `git` dans `ax ssh` : la session est `root`, les fichiers appartiennent à l'UID 1000 (voir l'exercice 2).
- **`ax ssh` échoue sur un droit d'accès** : votre compte doit pouvoir créer des `PodCertificateRequest` dans `ax-system`.
- **Installation de Substrate bloquée sur les `ClusterTrustBundle`** : cluster antérieur à Kubernetes 1.37.
- **`no matches for kind "PodMonitoring"`** : le composant `non-gke` n'a pas été appliqué (`SNAPSHOT_BACKEND` doit valoir `s3` hors GKE).
- **Aucune sandbox n'a de réseau, même avec une Gateway** : la documentation d'AX signale que certains nœuds ont besoin de `net.ipv4.conf.all.proxy_arp=1`.
- **`ax-postgres` reste `Pending`** : le cluster n'a pas de StorageClass par défaut.
- **`resource project with ID ... is not found`** (Scaleway) : le projet par défaut de votre profil `scw` n'existe pas ou n'est pas accessible avec cette clé. Exportez `SCW_DEFAULT_PROJECT_ID` (voir `scw account project list`).
- **`BucketAlreadyOwnedByYou`** (Scaleway, après un `apply` interrompu) : le bucket a été créé mais n'est pas dans l'état. `tofu import scaleway_object_bucket.snapshots fr-par/<nom>@<project-id>`, puis relancez `tofu apply`.
- **`denied: ... unauthorized` pendant le push de l'image** : `docker login` au registre de session non fait (étape 0).
- **`serveur LLM injoignable ou jeton refusé`** (variante locale) : le serveur LLM du poste est arrêté, écoute sur un autre port, ou exige un jeton (`LOCAL_LLM_API_KEY`).
- **L'agent tourne en rond ou ne termine pas** (variante locale) : modèle trop petit, ou contexte trop court (OpenCode perd alors le début de la conversation). Rechargez le modèle avec 32 000 tokens de contexte ou plus, ou essayez un modèle plus gros.
- **Le disque du Mac se remplit** (variante locale, Colima) : le disque virtuel ne rend pas seul l'espace libéré. Supprimez ce qui ne sert plus, puis lancez `colima ssh -- sudo fstrim -a`.

### Versions épinglées

Toutes dans [versions.env](versions.env) : AX v0.4.0, Agent Substrate v1.0.1, OpenCode v1.18.34, ripgrep 15.1.0, LiteLLM v1.103.2 et le registre local `registry:3` (ces deux dernières images épinglées par digest).

- AX v0.4.0 est compilé contre Substrate v1.0.0 ; la v1.0.1 en est le correctif. La v1.1.0 existe, mais AX ne la prend pas encore en référence. La variante locale utilise la v1.0.0, embarquée dans `ax local`.
- OpenCode et LiteLLM sont restés aux versions de l'atelier précédent : OpenCode v2 est un changement majeur, à évaluer séparément.

Avant de monter une version, relisez les notes de release et rejouez l'atelier complet.
