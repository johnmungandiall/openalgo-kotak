"""OpenAlgo market-hours scheduler.

Starts/stops all instances tagged openalgo-auto-stop=true.
Triggered by EventBridge rules (UTC cron):
  - openalgo-start-market: cron(30 3 ? * MON-FRI *)   = 09:00 IST
  - openalgo-stop-market:  cron(50 15 ? * MON-FRI *)  = 21:20 IST
"""
import boto3

INSTANCES_FILTER = [
    {"Name": "tag:openalgo-auto-stop", "Values": ["true"]}
]


def lambda_handler(event, context):
    ec2 = boto3.client("ec2")
    action = (event or {}).get("action", "")
    if action not in ("start", "stop"):
        raise ValueError("event.action must be 'start' or 'stop'")

    resp = ec2.describe_instances(Filters=INSTANCES_FILTER)
    instance_ids = [
        inst["InstanceId"]
        for reservation in resp["Reservations"]
        for inst in reservation["Instances"]
    ]

    if not instance_ids:
        return {"action": action, "instances": 0}

    getattr(ec2, f"{action}_instances")(InstanceIds=instance_ids)
    return {"action": action, "instances": len(instance_ids)}
