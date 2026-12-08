# OpenAlgo AWS multi-user deployment (per-user static IP, low-cost + fast)

Deploys one isolated OpenAlgo instance per user on AWS EC2, each with its **own
Elastic IP** — the static IP that user registers with Flattrade to obtain their
API key/secret.

## Cost + speed design
- **Instance**: `t4g.small` (Graviton2 ARM, 2 vCPU / 2 GiB) — ~50% cheaper than
  `t3.small` with equal-or-better speed. Compatible with OpenAlgo's stack
  (numba/scipy/pandas all ship aarch64 wheels). Fallback: `-InstanceType t3.small`.
- **Auto start/stop**: instances run only during market hours (09:00–21:20 IST,
  Mon–Fri) via an EventBridge + Lambda scheduler created by the deploy script.
  Outside those hours instances are stopped → you only pay for disk + the IP.
- **Region**: `ap-south-1` (Mumbai) — closest to Indian broker/exchange endpoints
  (lowest latency).

### Monthly estimate (per user, market-hours scheduler)
| Item | Cost |
|---|---|
| EC2 t4g.small (~267h market hours) | ~$3.0 (~₹250) |
| EBS gp3 20 GB | ~$1.6 (~₹135) |
| Public IPv4 / Elastic IP fee | ~$3.6 (~₹300) |
| S3 + data transfer | negligible |
| **Total** | **~$8.2 (~₹690)** |

3 users ≈ **~$25/month (~₹2,100)**. (24×7 on t3.small was ~$18/user.)

## Prerequisites
- AWS CLI installed and authenticated: `aws configure` (access key + secret) or
  `aws sso login`
- Default VPC in the region (AWS accounts have one by default)

## Usage
```powershell
cd deploy-aws
.\deploy-openalgo-users.ps1 -UserCount 3
```
Optional: `-InstanceType t3.small`, `-Region ap-south-1`, `-RepoPath <path>`.

## What it does
1. Packages the LOCAL fixed source (Flattrade patches), excluding `.git`, venv,
   `.env`, databases, keys, logs, node_modules.
2. Uploads it to a private S3 bucket (blocked to the public).
3. Creates an IAM role + instance profile with read-only access to that bucket.
4. Creates one security group (port 5000 open; SSH from your current IP).
5. Launches N Debian 13 instances (t4g.small ARM64, 20 GB gp3) with a bootstrap
   script that installs the app, generates a fresh `.env` (unique APP_KEY,
   pepper, HOST_SERVER = the instance's public IP), registers a systemd service,
   opens UFW, and waits for a healthy HTTP response.
6. Allocates + associates one Elastic IP per instance → each user's static IP.
7. Creates the market-hours scheduler (EventBridge rules + Lambda) that stops
   instances at 21:20 IST and starts them at 09:00 IST, Mon–Fri.

## Output
Table with: user name, static IP, URL (`http://<ip>:5000`), instance ID, and
the path to that user's `.pem` key pair (saved in `deploy-aws/keys/`).

## Giving a user access
1. Give the user their URL + static IP + `.pem`.
2. They register that IP on Flattrade and generate their API key/secret.
3. They open the URL, create their account, then Broker Configuration →
   Flattrade → enter key/secret + the redirect URL shown in the UI.

## Scheduler details
- Lambda `openalgo-instance-scheduler` (python3.12) starts/stops all instances
  tagged `openalgo-auto-stop=true`.
- EventBridge rules (UTC):
  - `openalgo-start-market`: `cron(28 3 ? * MON-FRI *)` = 08:58 IST (2 min before 09:00)
  - `openalgo-stop-market`: `cron(50 15 ? * MON-FRI *)` = 21:20 IST
- To change the stop time, edit the two cron strings in `deploy-openalgo-users.ps1` (section 8) and rerun the script.
- If 24×7 running is ever needed, stop the rules or remove the tag.

## Cleanup (per user, or all)
```powershell
# per user
aws ec2 disassociate-address --association-id <assoc-id>   # or release EIP
aws ec2 release-address --allocation-id <alloc-id>
aws ec2 terminate-instances --instance-ids <instance-id>
aws ec2 delete-key-pair --key-name openalgo-user-N
# full teardown: terminate all instances, release all EIPs, delete bucket,
# detach/delete IAM role+profile+policy, delete SG, delete Lambda + rules.
```

## Notes
- Port 5000 is HTTP (no TLS). For a hardened setup, put each instance behind a
  domain + Let's Encrypt (Certbot) — recommended before real money flows.
- Bootstrap log: `/var/log/openalgo-bootstrap.log` on each instance.
- The EIP survives stop/start — your users' IP never changes.
- If `t4g.small` install ever fails (ARM wheel missing), rerun with
  `-InstanceType t3.small` — the script picks the right AMI architecture itself.
