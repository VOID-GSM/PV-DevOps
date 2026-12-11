# PV-DevOps
VOID 동아리 운영 서비스 **PV**의 AWS 인프라(Terraform)와 운영 문서입니다.

## Architecture
![Architecture](architecture.svg)

주요 설계 결정과 이유는 [ADR](docs/README.md)에 정리했습니다.

| 구분 | 사용 기술 |
| --- | --- |
| IaC | Terraform (S3 backend, native lock) |
| CI/CD | GitHub Actions, OIDC, ECR, SSM Run Command |
| 런타임 | EC2(ARM), Docker Compose |
| 배포·저장 | CloudFront, S3, EBS, AWS Backup |
| 모니터링 | CloudWatch, EventBridge, SNS, Lambda, Budgets |
| 시크릿 | SSM Parameter Store (SecureString) |

## Repository

```
bootstrap/     # Terraform state 버킷 (최초 1회)
docs/          # 설계 결정 기록 (ADR) + README
modules/       # AWS 서비스 단위 모듈
functions/     # Lambda 소스 (헬스체크, Discord 알림)
main.tf        # 모듈 연결
providers.tf   # provider 버전, backend
```

## Infra 변경

```bash
git switch -c feat/<작업>
terraform fmt -recursive && terraform plan
# PR 생성 → CI(lint · plan) 통과 · plan 댓글 확인 → Squash merge
git switch main && git pull && terraform apply
```

- `main`은 PR과 CI(lint, plan) 통과가 필수입니다.
- lint: tflint(Terraform·AWS 규칙) + trivy(HIGH/CRITICAL 보안 설정 검사)

## Operations
**서버 접속:** SSH는 사용하지 않습니다. AWS 콘솔 → EC2 → 연결 → Session Manager

```bash
cd /data/backend
sudo docker compose ps
sudo docker compose logs --tail 100 backend
```

**수동 롤백:** 이전 커밋 SHA의 이미지로 다시 배포합니다.

```bash
MSYS_NO_PATHCONV=1 aws ssm send-command \
  --document-name pv-deploy \
  --instance-ids <INSTANCE_ID> \
  --parameters tag=<이전 커밋 SHA>
```

**시크릿 변경:** 다음 배포 때 서버 `.env`에 반영됩니다.

```bash
MSYS_NO_PATHCONV=1 aws ssm put-parameter \
  --name /pv/backend/<KEY> --type SecureString --value '<VALUE>' --overwrite
```

**오리진 검증 헤더 값 등록:** 최초 apply 후, 또는 값을 교체한 후 한 번 실행합니다. 이 값이 없으면 배포가 실패합니다([ADR 006](docs/adr/006-origin-verify-header.md)).

```bash
MSYS_NO_PATHCONV=1 aws ssm put-parameter --name /pv/backend/ORIGIN_VERIFY_SECRET \
  --type SecureString --value "$(terraform output -raw origin_verify_secret)" --overwrite
```

**OS 보안 패치:** 매주 일요일 05:00 KST에 보안 업데이트만 자동 설치하고, 필요할 때만 재부팅합니다([ADR 007](docs/adr/007-os-security-patch.md)). 즉시 실행하려면:

```bash
MSYS_NO_PATHCONV=1 aws ssm send-command --document-name pv-os-patch --instance-ids <INSTANCE_ID>
```
> ⚠️ 재부팅이 필요한 업데이트가 있으면 1분 뒤 서버가 재부팅됩니다(1~3분 중단). 정기 실행과 달리 백업 직후가 아니므로 필요하면 AWS Backup 콘솔에서 온디맨드 백업을 먼저 실행하세요.

## Security

- GitHub Actions는 OIDC로 인증하며 장기 Access Key를 쓰지 않습니다.
- 배포 역할은 지정한 SSM 문서만 실행할 수 있습니다. PR plan 역할은 읽기 전용이며 그 안에서도 SSM 파라미터 값·state 외 S3 객체·CloudWatch 로그 본문 조회는 명시적으로 차단합니다.
- EC2는 CloudFront IP 대역에서 오는 80번 포트만 허용하고 우리 배포가 붙이는 비밀 헤더(`X-Origin-Verify`)가 없으면 백엔드가 403을 반환합니다. IMDSv2를 강제합니다.
- 앱 시크릿(DB 비밀번호 등)은 SSM Parameter Store에만 두고 Terraform 코드와 state에 남기지 않습니다. 예외로 `X-Origin-Verify` 값은 Terraform이 생성하므로 state와 CloudFront 설정에 남습니다. 계정 읽기 권한(PR plan 역할 포함)으로 볼 수 있는 값이라 DB 비밀번호보다 낮은 등급으로 분류합니다([ADR 006](docs/adr/006-origin-verify-header.md)).
- PR마다 trivy로 보안 설정을 검사합니다. 비용·설계상 적용하지 않은 항목(WAF, SNS 암호화, VPC 엔드포인트 등)은 사유와 함께 예외로 기록합니다(`.trivyignore`, 리소스별 인라인 주석).
- 외부 GitHub Actions는 모두 커밋 SHA로 고정합니다. SHA 고정 Action은 Dependabot 취약점 알림 대상이 아니므로 Dependabot이 월 1회 minor·patch 업데이트를 묶어 PR로 올립니다(공개 후 7일 지난 버전만). major 업데이트는 분기마다 수동으로 검토합니다.
- 외부에서 받는 바이너리는 버전을 고정하고 SHA256 체크섬을 검증한 뒤 설치합니다(CI의 trivy, EC2의 docker compose).

## Monitoring

| 이벤트 | 대응 |
| --- | --- |
| EC2 상태 검사 실패 | 자동 복구 / 재부팅 + 알림 |
| 웹 접속 · API 헬스체크(DB 연결 포함) 2회 연속 실패 | 알림 |
| CPU 과부하 · 크레딧 부족 | 알림 |
| 백업 실패 | 알림 |
| OS 보안 패치 실패 | 알림 |
| 월 예산 80%(실제) · 100%(예상) | 알림 |

모든 알림은 Discord로 전송됩니다.

## Cost
월 약 **$22** (세전, 2026-10 예상 청구액 기준)

| 항목 | 월 비용 (USD) |
| --- | --- |
| EC2 t4g.small | $15.97 |
| Public IPv4 (EIP) | $3.63 |
| EBS (root + data, snapshot) | $2.17 |
| S3 | $0.02 |
| CloudFront · ECR · Lambda · CloudWatch · SNS · Backup | $0.00 |
| **합계 (세전)** | **$21.79** |
| 부가세 (10%) | $2.18 |
| **청구액** | **$23.97** |

NAT Gateway(월 $40+)와 ALB(월 $16+) 없이 CloudFront 경로 라우팅으로 구성해 고정비를 줄였습니다.
