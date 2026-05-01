# Software Requirements Specification (SRS)
## K3s Infrastructure as Code

**Version:** 1.0  
**Date:** March 2026  
**Status:** Comprehensive  

---

## 1. Executive Summary

This document specifies all functional and non-functional requirements for the K3s Infrastructure as Code (IaC) repository. The system provides a production-ready, modular framework for deploying and managing Kubernetes (K3s) on-premises across three deployment environments with automated provisioning, component lifecycle management, and operational tooling.

---

## 2. System Overview

### 2.1 Purpose
Automated infrastructure provisioning and management for on-premises Kubernetes deployments with support for:
- Single-node testing environments
- Multi-node lab/QA environments
- Production-grade multi-node clusters with high availability

### 2.2 Key Capabilities
- Infrastructure as Code (IaC) via Ansible
- Modular component deployment
- Environment-specific configuration
- Cluster lifecycle management
- Observability and monitoring
- Automated backup and recovery
- CI/CD integration with GitHub Actions

---

## 3. Functional Requirements

### 3.1 Kubernetes Cluster Installation & Management

#### 3.1.1 K3s Cluster Provisioning
- **Install K3s master node** from official K3s distribution via curl script
- **K3s version management** via get.k3s.io channel
- **Configure K3s service** to run as systemd unit with auto-start enabled
- **Verify cluster readiness** via kubectl API connectivity (with retries)
- **Support single and multi-node deployments** via Ansible inventory

#### 3.1.2 Master Node Setup
- Install K3s server binary with cluster initialization
- Generate and store node authentication token for worker joins
- Verify Kubernetes API availability before component deployment
- Configure kubeconfig at /etc/rancher/k3s/k3s.yaml

#### 3.1.3 Worker Node Management
- Install K3s agent binary on worker nodes
- Join workers to cluster using master token
- Support multiple worker nodes (2-4 in lab, 4+ in production)
- Allow workers to be unlicensed or licensed as per config

#### 3.1.4 Cluster Teardown
- Remove all Helm releases cleanly
- Delete namespaces (except backup namespace for data retention)
- Uninstall K3s server and agent binaries
- Preserve backup data across cluster rebuilds

---

### 3.2 Load Balancing

#### 3.2.1 MetalLB Load Balancer
- Deploy MetalLB v0.13.12 via kubectl manifests
- Configure IP address pools per environment:
  - **Local-testing:** 127.0.0.50-127.0.0.70 (loopback range)
  - **Lab-testing:** Configurable range for QA network
  - **Production:** Configurable high-capacity pool (e.g., 10.0.0.50-10.0.0.100)
- Create and manage IPAddressPool resources
- Support LoadBalancer service type exposure

#### 3.2.2 Load Balancer Readiness
- Wait for MetalLB controller deployment to be ready (status.readyReplicas ≥ 1)
- Verify controller pod status before declaring success
- Retry on transient failures (up to 3 attempts, 10s delay)

---

### 3.3 Ingress & Routing

#### 3.3.1 NGINX Ingress Controller
- Deploy via Helm (ingress-nginx repo)
- Configure service type as LoadBalancer
- Support configurable replica counts per environment:
  - **Local-testing:** 1 replica
  - **Lab-testing:** 1-2 replicas
  - **Production:** 2-5 replicas
- Expose standard HTTP/HTTPS ports
- Support Ingress resource routing to backend services

#### 3.3.2 Traefik Ingress (Optional)
- Deploy Traefik via Helm when enabled in config
- Configure dashboard endpoint
- Support web and websecure entry points
- Expose as LoadBalancer service
- Allow ingress routing via TraefikRoute CRDs

#### 3.3.3 Ingress Configuration
- Dynamically enable/disable ingress type via configuration
- Support both NGINX and Traefik (mutually exclusive)
- Helm deployment with configurable replica counts
- Wait for controller readiness (status.readyReplicas ≥ 1)

---

### 3.4 TLS/Certificate Management

#### 3.4.1 Cert-Manager Deployment
- Install Cert-Manager via Helm (jetstack repo)
- Enable CRD creation during installation
- Configure leader election namespace
- Support configurable replica counts:
  - **Local-testing:** 1 replica
  - **Lab-testing:** 1 replica
  - **Production:** 2 replicas (HA)

#### 3.4.2 Certificate Provisioning
- Support Certificate and ClusterIssuer CRDs
- Enable automatic TLS certificate management
- Support both self-signed and external CA configurations
- Facilitate ACME-based certificate issuance (optional)

#### 3.4.3 Readiness Verification
- Wait for cert-manager deployment to be ready
- Verify CRD availability before issuer configuration

---

### 3.5 Object Storage (MinIO)

#### 3.5.1 MinIO Deployment Modes
- **Standalone mode:** Single-replica deployment for development
  - Suitable for local-testing environments
  - Size: configurable (default 1Gi)
  
- **Distributed mode:** Multi-replica setup for production
  - Suitable for lab-testing and production (4+ replicas)
  - Size: Large persistent storage (default 50Gi for production)
  - Supports S3-API-compatible operations

#### 3.5.2 MinIO Configuration
- Root user/password management via config
- Persistence with configurable storage size
- Create default buckets:
  - `artifacts` — for build artifacts and CI/CD outputs
  - `runner-cache` — for GitHub Actions runner cache
  - Custom additional buckets as needed
- Support versioning and lifecycle policies

#### 3.5.3 MinIO Integration
- Expose MinIO service internally (minio.minio.svc.cluster.local:9000)
- Support bucket initialization via MinIO client (mc) sidecar
- Enable GitHub ARC runners to access artifacts

#### 3.5.4 MinIO Readiness
- Wait for Deployment (standalone) or StatefulSet (distributed) to reach ready state
- Verify at least 1 ready replica
- Retry with exponential backoff (up to 24 attempts, 5s delay)

---

### 3.6 Observability & Monitoring

#### 3.6.1 Prometheus Deployment
- Deploy Prometheus via Helm (prometheus-community repo)
- Configurable replica counts:
  - **Local/Lab:** 1 replica
  - **Production:** 2 replicas (HA)
- Automatic service discovery of metrics endpoints
- Default 15-day retention for metrics

#### 3.6.2 Loki Log Aggregation
- Deploy Loki stack via Helm (grafana repo)
- Include Promtail for log shipping from all nodes
- Standalone Loki instance (separate from Prometheus/Grafana)
- Support multi-tenancy if needed

#### 3.6.3 Grafana Visualization
- Deploy Grafana via Helm with configurable replicas
- Pre-configure datasources:
  - Prometheus at http://prometheus-server.monitoring.svc.cluster.local
  - Loki at http://loki.monitoring.svc.cluster.local:3100
- Support custom dashboards for cluster health, node metrics, application metrics
- Default credentials provisioned on startup

#### 3.6.4 Observability Features
- Automatic metrics exposure from Prometheus
- Log aggregation from all pods/nodes via Loki
- Unified visualization via Grafana dashboard
- Service discovery for new workloads
- Alert rule support (to be configured per environment)

---

### 3.7 CI/CD Integration

#### 3.7.1 GitHub Actions Runner Scale Sets (ARC)
- Deploy ARC controller via Helm (GitHub OCI registry)
- Deploy runner scale set in separate namespace
- **Controller namespace:** `arc-systems` (configurable)
- **Runner namespace:** `arc-runners` (configurable)

#### 3.7.2 ARC Configuration
- GitHub configuration URL (org or repo-level)
- GitHub Personal Access Token (PAT) for authentication
- Configurable auto-scaling parameters:
  - **Min runners:** Environment-specific (default 1)
  - **Max runners:** Environment-specific (default varies)
- Runner image: ghcr.io/actions/actions-runner:latest

#### 3.7.3 ARC Integration with MinIO
- Mount MinIO credentials as secrets in runner pods
- Enable runners to access artifact buckets
- Support CI/CD workflows with artifact caching

#### 3.7.4 Credential Management
- Require GITHUB_CONFIG_URL and GITHUB_PAT environment variables
- Skip ARC deployment gracefully if credentials missing
- Store credentials as Kubernetes secrets
- Support credential rotation

---

### 3.8 Data Protection & Backup

#### 3.8.1 Backup Strategy
- **Type:** Local directory (single-node) or NFS mount (multi-node/production)
- **Scope:** MinIO artifacts and Loki logs
- **Schedule:** CronJob-based incremental backups
  - Local-testing: Optional/infrequent
  - Lab-testing: Every 6 hours
  - Production: Every 2 hours

#### 3.8.2 MinIO Backup
- Use MinIO client (mc) for incremental sync
- Mirror all MinIO buckets to backup destination
- Only transfer new/modified objects (`--newer-than` flag)
- Support both single and distributed MinIO modes

#### 3.8.3 Loki Log Backup
- Access Loki pod's PVC directly via sidecar volume mount
- Copy logs to backup destination periodically
- Preserve log directory structure

#### 3.8.4 Backup Infrastructure
- Create dedicated `backup` namespace
- Support local path backup:
  - Create host directory: /backup/k3s-data
  - Permissions: 0755
  
- Support NFS backup:
  - Create PersistentVolume pointing to NFS server
  - Create PersistentVolumeClaim
  - Mount in backup pods
  
- Configurable retention policy:
  - Default: 30 days
  - Production: 90 days
  - Automated cleanup of expired backups

#### 3.8.5 Backup Namespace Preservation
- Preserve backup namespace during cluster teardown
- Preserve backup data across cluster rebuilds
- Allow manual cleanup of backup resources when needed

---

### 3.9 Cluster Management & Operations

#### 3.9.1 Deployment Dashboard
- Web-based UI (HTML/CSS/JavaScript) for cluster management
- Cluster status display:
  - Overall health status
  - Per-node readiness status
  - Component health (MetalLB, Ingress, MinIO, Observability)

#### 3.9.2 Dashboard Actions
- Cluster status refresh button
- One-click deployment of individual components:
  - Full cluster setup
  - Node provisioning
  - K3s installation
  - MetalLB deployment
  - Ingress controller deployment
  - Cert-Manager deployment
  - MinIO deployment
  - Observability stack deployment
  - RBAC setup
- Cluster teardown action (with confirmation)

#### 3.9.3 Operations API (Backend)
- Flask-based REST API
- `/api/status` endpoint — returns cluster health and component status
- `/api/run` endpoint — executes deployment scripts
- `/api/logs/<logfile>` endpoint — retrieves execution logs
- Script execution with logging to files
- Safe script filtering (no path traversal, bash scripts only)

#### 3.9.4 Console Output
- Real-time or near-real-time display of script execution logs
- Persistent log storage
- Log retrieval via HTTP API

---

### 3.10 Configuration Management

#### 3.10.1 Environment-Specific Configs
- **Local-testing.yaml:**
  - Single master node (localhost)
  - Single-replica deployments
  - Loopback IP range for MetalLB
  - Minimal storage (1Gi MinIO)
  
- **Lab-testing.yaml:**
  - Master + 2-3 worker nodes
  - Moderate replica counts
  - Lab network IP ranges
  - Moderate storage (10-20Gi MinIO)
  - Full observability stack
  
- **Production.yaml:**
  - Master + 4+ worker nodes
  - High availability replica counts
  - Large IP range reservations
  - Large storage (50Gi+ MinIO, distributed)
  - Enterprise observability with alerts
  - NFS backup instead of local

#### 3.10.2 Configuration Parameters
- **Master node:**
  - Hostname, IP address
  - Licensed status

- **Worker nodes:**
  - Per-worker hostname and IP
  - Licensed status flexibility

- **Component flags:** Enable/disable per component
- **Replica counts:** Configurable for each deployable component
- **Storage sizes:** Configurable for persistent volumes
- **IP ranges:** MetalLB pool configuration
- **Credentials:** MinIO root user/password

#### 3.10.3 Environment Variable Substitution
- Support for environment variable overrides in configs
- Examples:
  - `LOCAL_NODE_HOSTNAME`, `LOCAL_NODE_IP`
  - `PROD_MASTER_HOST`, `PROD_MASTER_IP`
  - `PROD_WORKER_*_HOST`, `PROD_WORKER_*_IP`
  - `GITHUB_CONFIG_URL`, `GITHUB_PAT`
  - `PROD_NFS_SERVER`, `PROD_NFS_PATH`

---

### 3.11 Deployment Orchestration

#### 3.11.1 Main Playbook Execution
- Unified entry point: `playbooks/main.yml`
- Accepts config file via `--extra-vars "@configs/<env>.yaml"`
- Supports optional GitHub ARC credentials

#### 3.11.2 Execution Flow
1. **Play 1:** Install K3s master
   - Display deployment parameters
   - Run master installation tasks
   
2. **Play 2:** Join workers (skipped if no workers defined)
   - Install K3s agents
   - Join to cluster
   
3. **Play 3:** Deploy cluster components (master only)
   - Add Helm repositories (ingress-nginx, traefik, jetstack, minio, etc.)
   - Deploy components in order based on config
   - Wait for each component to reach ready state

#### 3.11.3 Helm Repository Management
- Automatic Helm repo addition with retry logic
- Support for community and official repos:
  - ingress-nginx (Kubernetes)
  - traefik (Traefik Labs)
  - jetstack (Cert-Manager)
  - minio (MinIO)
  - prometheus-community (Prometheus)
  - grafana (Loki, Grafana)

---

### 3.12 Component Health Verification

#### 3.12.1 Deployment Readiness Checks
- Verify components reach `status.readyReplicas ≥ 1` before proceeding
- Support for Deployments (NGINX, Traefik, Grafana) and StatefulSets (MinIO distributed)
- Configurable retry logic:
  - Default: 3-5 retries
  - Each retry: 5-10s delay
  - Total timeout: 10m per component deployment

#### 3.12.2 Cluster Verification
- kubectl cluster-info connectivity check
- K3s token readability verification
- Namespace creation confirmation
- CRD availability verification

---

## 4. Non-Functional Requirements

### 4.1 Performance
- Single-node cluster deployment: < 15 minutes
- Multi-node cluster deployment: < 30 minutes
- Component deployment time: 2-5 minutes per component
- Helm chart deployment with --wait flag for reliability

### 4.2 Reliability
- Retry logic for transient Helm/kubectl failures (up to 3 attempts)
- Exponential backoff for pod readiness checks
- Graceful handling of missing components/credentials
- Backup data preserved across cluster rebuilds

### 4.3 Scalability
- Support 1-4+ node clusters
- Configurable replica counts for HA scenarios
- MetalLB IP pool sizing per environment
- MinIO distributed mode for multi-replica storage

### 4.4 Security
- Root/sudo access required for K3s/system component installation
- Kubernetes RBAC support (local method)
- MinIO root credential management
- GitHub PAT credential handling via environment variables
- Secret storage for ARC credentials

### 4.5 Maintainability
- Modular playbook structure (separate files per component)
- Environment-specific YAML configs (local, lab, prod)
- Ansible best practices (tasks, handlers, variables)
- Clear documentation in playbooks

### 4.6 Usability
- Simple command-line invocation (ansible-playbook with configs)
- Web dashboard for visual status and one-click actions
- Descriptive logging and error messages
- Helm deployment with clear namespace organization

---

## 5. Design Constraints

### 5.1 Technology Stack
- **IaC:** Ansible 2.15+ with kubernetes.core and community.general collections
- **Container Platform:** K3s (lightweight Kubernetes)
- **Package Manager:** Helm 3.x
- **Load Balancer:** MetalLB 0.13.12
- **Ingress:** NGINX or Traefik (configurable)
- **Certificate Management:** Cert-Manager
- **Storage:** MinIO (S3-compatible)
- **Monitoring:** Prometheus + Loki + Grafana
- **CI/CD:** GitHub Actions Runner Scale Sets (ARC)
- **Backup:** Local or NFS-based

### 5.2 Network Requirements
- Host network connectivity for SSH to worker nodes
- MetalLB IP range availability (configurable per environment)
- NFS server connectivity (for production backups)

### 5.3 System Requirements
- Control node: Ansible 2.15+, Python 3.8+, kubectl, helm
- Master node: Ubuntu/CentOS/RHEL, curl, systemd
- Worker nodes: Same as master, plus SSH access from control node

---

## 6. Test Scenarios & Coverage

### 6.1 Installation Scenarios
- [ ] Deploy single-node K3s cluster (local-testing)
- [ ] Deploy multi-node K3s cluster (lab-testing)
- [ ] Deploy production-grade HA cluster (production)
- [ ] Install each component independently
- [ ] Install with components disabled (config flags)
- [ ] Verify cluster readiness after each deployment

### 6.2 Component Scenarios
- [ ] MetalLB IP pool assignment and service exposure
- [ ] NGINX Ingress routing to backend services
- [ ] Traefik dashboard accessibility
- [ ] Cert-Manager certificate issuance
- [ ] MinIO bucket creation and S3 API access
- [ ] Prometheus metrics collection
- [ ] Loki log aggregation from all pods
- [ ] Grafana dashboard with Prometheus/Loki datasources
- [ ] GitHub ARC runner scaling based on demand

### 6.3 Cluster Lifecycle Scenarios
- [ ] Full cluster setup from scratch
- [ ] Add worker nodes to existing cluster
- [ ] Upgrade individual component (Helm chart)
- [ ] Remove a component via config flag
- [ ] Complete cluster teardown
- [ ] Cluster rebuild with data preservation (backup)

### 6.4 Configuration Scenarios
- [ ] Environment variable override in configs
- [ ] Custom IP ranges for MetalLB
- [ ] Custom storage sizes for MinIO/Prometheus
- [ ] Custom replica counts per environment
- [ ] Enable/disable components dynamically
- [ ] Switch between NGINX and Traefik ingress

### 6.5 Backup & Recovery Scenarios
- [ ] BackupCronJob creation and scheduling
- [ ] MinIO bucket incremental sync
- [ ] Loki log directory backup
- [ ] Local backup directory creation
- [ ] NFS PersistentVolume creation and mounting
- [ ] Backup data retention policy enforcement
- [ ] Backup namespace preservation during teardown

### 6.6 Dashboard Scenarios
- [ ] Cluster status display accuracy
- [ ] Component health visualization
- [ ] One-click deployment of individual components
- [ ] Script execution and log retrieval
- [ ] Cluster teardown action confirmation
- [ ] API endpoint (.status, /api/run, /api/logs) functionality

### 6.7 Error Handling Scenarios
- [ ] Missing GitHub credentials (skip ARC gracefully)
- [ ] Helm repo unreachable (retry with backoff)
- [ ] Pod not becoming ready (fail with clear error)
- [ ] Worker join failure (error and halt)
- [ ] NFS server unreachable (skip NFS setup)
- [ ] Insufficient disk space (detect and warn)

### 6.8 Kubernetes Integration Scenarios
- [ ] kubectl cluster-info works post-installation
- [ ] All namespaces created correctly
- [ ] All CRDs registered (Cert-Manager, MetalLB)
- [ ] All services exposed correctly
- [ ] All volumes mounted and accessible
- [ ] Pod logs accessible via kubectl

---

## 7. Known Limitations & Future Enhancements

### 7.1 Current Limitations
- MetalLB configured for ARP-based load balancing only (no BGP)
- No LDAP/external auth integration (local RBAC only)
- Traefik and NGINX are mutually exclusive
- No automated certificate renewal setup
- Manual disaster recovery procedure (not fully automated)

### 7.2 Future Enhancements
- BGP support for MetalLB in production
- LDAP/OIDC integration for user authentication
- Istio service mesh support (optional)
- Velero for application-aware backups
- Policy enforcement with OPA/Gatekeeper
- Network policies for pod-to-pod communication
- Sealed Secrets for credential management
- Multi-cluster federation support

---

## 8. Glossary

| Term | Definition |
|------|-----------|
| **K3s** | Lightweight Kubernetes distribution optimized for edge/on-premise |
| **IaC** | Infrastructure as Code — managing infra via code/configs |
| **MetalLB** | Bare-metal load balancer for Kubernetes |
| **Helm** | Package manager for Kubernetes |
| **ARC** | GitHub Actions Runner Controller for auto-scaled CI/CD runners |
| **MinIO** | S3-compatible object storage system |
| **Prometheus** | Metrics collection and monitoring system |
| **Loki** | Log aggregation system |
| **Grafana** | Visualization platform for metrics and logs |
| **CRD** | Custom Resource Definition — extends Kubernetes API |
| **PVC/PV** | PersistentVolumeClaim / PersistentVolume — storage abstraction |
| **HA** | High Availability — redundancy for fault tolerance |
| **NFS** | Network File System — shared storage protocol |

---

## 9. Document History

| Version | Date | Author | Changes |
|---------|------|--------|---------|
| 1.0 | Mar 2026 | Generator | Initial comprehensive SRS |

---

## 10. Approval & Sign-Off

- **Generated:** March 22, 2026
- **Status:** Comprehensive repository coverage
- **Scope:** All documented features in infra_as_code
