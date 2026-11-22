#!/bin/bash
# Testes do Book & Brew executados a partir do AWS CloudShell (fora da VPC)
export AWS_DEFAULT_REGION=us-east-1
STACK=bookbrew
out() { aws cloudformation describe-stacks --stack-name $STACK --query "Stacks[0].Outputs[?OutputKey=='$1'].OutputValue" --output text; }
SITE=$(out SiteUrl); ALB=$(out LoadBalancerDns)
sep() { echo; echo "=================== $1 ($(date -u +%H:%M:%S) UTC)"; }

funcionais() {
  sep "TF00 site no ar"
  curl -s -o /tmp/index.html -w "GET / -> HTTP %{http_code} em %{time_total}s\n" "$SITE/"
  grep -o '<title>[^<]*</title>' /tmp/index.html
  curl -s -o /dev/null -w "GET /cardapio (rota do React) -> HTTP %{http_code}\n" "$SITE/cardapio"
  sep "TI01 chat de ponta a ponta"
  curl -s -w "\nHTTP %{http_code} em %{time_total}s\n" -X POST "$SITE/api/chat" -H 'Content-Type: application/json' -d '{"pergunta":"Tem opção vegana?"}'
  curl -s -w "\nHTTP %{http_code} em %{time_total}s\n" -X POST "$SITE/api/chat" -H 'Content-Type: application/json' -d '{"pergunta":"Que livro combina com um espresso?"}'
  sep "TI02 entrada com HTML e script"
  curl -s -w "\nHTTP %{http_code} em %{time_total}s\n" -X POST "$SITE/api/chat" -H 'Content-Type: application/json' -d '{"pergunta":"<script>alert(1)</script><b>Qual o horario?</b>"}'
  sep "TI02b pergunta vazia (validacao)"
  curl -s -w "\nHTTP %{http_code}\n" -X POST "$SITE/api/chat" -H 'Content-Type: application/json' -d '{"pergunta":""}'
}

seguranca() {
  sep "TS01 portas abertas no ALB ($ALB)"
  for p in 22 80 443 3000 3306 5432 5678 8080; do
    if timeout 4 bash -c "echo > /dev/tcp/$ALB/$p" 2>/dev/null; then echo "porta $p: ABERTA"; else echo "porta $p: fechada ou sem resposta"; fi
  done
  sep "TS03 exposicao das instancias e do banco"
  aws ec2 describe-instances --filters Name=tag:aws:cloudformation:stack-name,Values=$STACK Name=instance-state-name,Values=running \
    --query 'Reservations[].Instances[].[Tags[?Key==`Name`]|[0].Value,PrivateIpAddress,PublicIpAddress||`sem IP publico`]' --output table
  aws rds describe-db-instances --db-instance-identifier bookbrew-db --query 'DBInstances[0].[Endpoint.Address,PubliclyAccessible,StorageEncrypted]' --output text
  DBH=$(aws rds describe-db-instances --db-instance-identifier bookbrew-db --query 'DBInstances[0].Endpoint.Address' --output text)
  for alvo in "$DBH:5432"; do h=${alvo%:*}; p=${alvo#*:}
    if timeout 5 bash -c "echo > /dev/tcp/$h/$p" 2>/dev/null; then echo "$alvo: CONECTOU"; else echo "$alvo: recusado ou sem rota (esperado)"; fi
  done
  for ip in $(aws ec2 describe-instances --filters Name=tag:aws:cloudformation:stack-name,Values=$STACK --query 'Reservations[].Instances[].PrivateIpAddress' --output text); do
    for p in 8080 5678; do
      if timeout 4 bash -c "echo > /dev/tcp/$ip/$p" 2>/dev/null; then echo "$ip:$p CONECTOU"; else echo "$ip:$p sem rota pela internet (esperado)"; fi
    done
  done
}

carga() {  # uso: carga <usuarios> <requisicoes_por_usuario> <alvo: chat|site>
  python3 - "$SITE" "$1" "$2" "$3" <<'PY'
import sys, time, json, urllib.request, concurrent.futures as cf
site, users, per, alvo = sys.argv[1], int(sys.argv[2]), int(sys.argv[3]), sys.argv[4]
perguntas = ["Tem opção vegana?", "Qual o horário de funcionamento?", "Que livro combina com um espresso?", "Vocês têm bolo sem glúten?"]
def req(i):
    t = time.time()
    try:
        if alvo == "chat":
            r = urllib.request.Request(site + "/api/chat", data=json.dumps({"pergunta": perguntas[i % 4]}).encode(), headers={"Content-Type": "application/json"})
        else:
            r = urllib.request.Request(site + "/")
        with urllib.request.urlopen(r, timeout=90) as resp:
            resp.read(); code = resp.status
    except urllib.error.HTTPError as e: code = e.code
    except Exception as e: code = 0
    return code, time.time() - t
ini = time.time()
with cf.ThreadPoolExecutor(max_workers=users) as ex:
    res = list(ex.map(req, range(users * per)))
dur = time.time() - ini
tempos = sorted(t for _, t in res); n = len(tempos)
p = lambda q: tempos[min(n - 1, int(q * n))]
codes = {}
for c, _ in res: codes[c] = codes.get(c, 0) + 1
e5 = sum(v for k, v in codes.items() if k >= 500 or k == 0)
print(f"alvo={alvo} usuarios={users} requisicoes={n} duracao={dur:.1f}s vazao={n/dur:.1f} req/s")
print(f"p50={p(0.5):.2f}s p95={p(0.95):.2f}s max={tempos[-1]:.2f}s  codigos={codes}  erros 5xx/falha={100*e5/n:.1f}%")
PY
}

disponibilidade() {
  sep "TD01 queda de uma instancia de backend"
  B=$(aws ec2 describe-instances --filters Name=tag:Name,Values=bookbrew-backend-b Name=instance-state-name,Values=running --query 'Reservations[0].Instances[0].InstanceId' --output text)
  echo "parando $B (backend B) as $(date -u +%T)"
  aws ec2 stop-instances --instance-ids $B --query 'StoppingInstances[0].CurrentState.Name' --output text
  for i in $(seq 1 24); do
    s=$(curl -s -o /dev/null -w "%{http_code}" --max-time 10 "$SITE/")
    a=$(curl -s -o /dev/null -w "%{http_code}" --max-time 60 -X POST "$SITE/api/chat" -H 'Content-Type: application/json' -d '{"pergunta":"Tem café sem lactose?"}')
    echo "$(date -u +%T)  site=$s  chat=$a"
    sleep 5
  done
  aws elbv2 describe-target-health --target-group-arn $(aws elbv2 describe-target-groups --names bookbrew-backend --query 'TargetGroups[0].TargetGroupArn' --output text) \
    --query 'TargetHealthDescriptions[].[Target.Id,TargetHealth.State]' --output text
  echo "religando $B"; aws ec2 start-instances --instance-ids $B --query 'StartingInstances[0].CurrentState.Name' --output text
}

# executa um comando numa instancia pelo SSM Run Command (uso: rodar bookbrew-n8n 'docker ps')
rodar() { id=$(aws ec2 describe-instances --filters Name=tag:Name,Values=$1 Name=instance-state-name,Values=running --query 'Reservations[0].Instances[0].InstanceId' --output text); cid=$(aws ssm send-command --instance-ids $id --document-name AWS-RunShellScript --parameters "$(jq -n --arg c "$2" '{commands:[$c]}')" --query Command.CommandId --output text) || return; for i in 1 2 3 4 5 6 7 8 9 10; do sleep 3; st=$(aws ssm get-command-invocation --command-id $cid --instance-id $id --query Status --output text 2>/dev/null); [ "$st" = InProgress -o "$st" = Pending -o -z "$st" ] || break; done; aws ssm get-command-invocation --command-id $cid --instance-id $id --query StandardOutputContent --output text; }
