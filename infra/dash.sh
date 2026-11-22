A=$(aws ec2 describe-instances --filters Name=tag:Name,Values=bookbrew-backend-a --query 'Reservations[0].Instances[0].InstanceId' --output text)
B=$(aws ec2 describe-instances --filters Name=tag:Name,Values=bookbrew-backend-b --query 'Reservations[0].Instances[0].InstanceId' --output text)
N=$(aws ec2 describe-instances --filters Name=tag:Name,Values=bookbrew-n8n --query 'Reservations[0].Instances[0].InstanceId' --output text)
LB=$(aws elbv2 describe-load-balancers --names bookbrew-alb --query 'LoadBalancers[0].LoadBalancerArn' --output text | cut -d/ -f2-)
TG=$(aws elbv2 describe-target-groups --names bookbrew-backend --query 'TargetGroups[0].TargetGroupArn' --output text | cut -d: -f6)
cat > dash.json <<J
{"widgets":[
{"type":"metric","x":0,"y":0,"width":12,"height":6,"properties":{"title":"CPU das instancias EC2 (%)","region":"us-east-1","stat":"Maximum","period":60,"view":"timeSeries","metrics":[["AWS/EC2","CPUUtilization","InstanceId","$A",{"label":"backend A"}],["...","$B",{"label":"backend B"}],["...","$N",{"label":"n8n"}]]}},
{"type":"metric","x":12,"y":0,"width":12,"height":6,"properties":{"title":"ALB - requisicoes por minuto","region":"us-east-1","stat":"Sum","period":60,"view":"timeSeries","metrics":[["AWS/ApplicationELB","RequestCount","LoadBalancer","$LB"]]}},
{"type":"metric","x":0,"y":6,"width":12,"height":6,"properties":{"title":"API - tempo de resposta (s, p95) e erros 5xx","region":"us-east-1","period":60,"view":"timeSeries","metrics":[["AWS/ApplicationELB","TargetResponseTime","TargetGroup","$TG","LoadBalancer","$LB",{"stat":"p95","label":"tempo p95"}],["AWS/ApplicationELB","HTTPCode_Target_5XX_Count","TargetGroup","$TG","LoadBalancer","$LB",{"stat":"Sum","yAxis":"right","label":"erros 5xx"}]]}},
{"type":"metric","x":12,"y":6,"width":12,"height":6,"properties":{"title":"RDS - CPU (%) e memoria livre","region":"us-east-1","period":60,"view":"timeSeries","metrics":[["AWS/RDS","CPUUtilization","DBInstanceIdentifier","bookbrew-db",{"stat":"Maximum"}],["AWS/RDS","FreeableMemory","DBInstanceIdentifier","bookbrew-db",{"stat":"Minimum","yAxis":"right"}]]}}
]}
J
aws cloudwatch put-dashboard --dashboard-name BookBrew --dashboard-body file://dash.json --query 'DashboardValidationMessages' --output text && echo PAINEL_CRIADO
for i in $A $B $N; do echo "$i CPU max: $(aws cloudwatch get-metric-statistics --namespace AWS/EC2 --metric-name CPUUtilization --dimensions Name=InstanceId,Value=$i --start-time 2026-11-21T21:44:00Z --end-time 2026-11-21T21:56:00Z --period 720 --statistics Maximum Average --query 'Datapoints[0].[Maximum,Average]' --output text)"; done
echo "RDS mem livre min (MB): $(aws cloudwatch get-metric-statistics --namespace AWS/RDS --metric-name FreeableMemory --dimensions Name=DBInstanceIdentifier,Value=bookbrew-db --start-time 2026-11-21T21:44:00Z --end-time 2026-11-21T21:56:00Z --period 720 --statistics Minimum --query 'Datapoints[0].Minimum' --output text | awk '{printf "%.0f", $1/1048576}')"
echo "RDS CPU max: $(aws cloudwatch get-metric-statistics --namespace AWS/RDS --metric-name CPUUtilization --dimensions Name=DBInstanceIdentifier,Value=bookbrew-db --start-time 2026-11-21T21:44:00Z --end-time 2026-11-21T21:56:00Z --period 720 --statistics Maximum --query 'Datapoints[0].Maximum' --output text)"
