#!/usr/bin/env python3
"""Build/start only disposable localhost PB+Caddy containers; never touch production."""
import argparse
import pathlib
import subprocess
import tempfile
import uuid

parser=argparse.ArgumentParser(description=__doc__)
parser.add_argument('--image',default='shopbandit-account:phase2')
parser.add_argument('--tools-image',default='shopbandit-account-tools:test')
parser.add_argument('--caddy-image',default='caddy:2.11.3-alpine')
parser.add_argument('--docker-caddy',action='store_true',help='Test :80 with pocketbase:8090 on a separate Docker bridge')
args=parser.parse_args()
root=pathlib.Path(__file__).resolve().parents[2]
suffix=uuid.uuid4().hex[:10]
pb='sb-account-pb-'+suffix
caddy='sb-account-caddy-'+suffix
network='sb-account-network-'+suffix

def docker(*parts,capture=False):
    return subprocess.run(['docker',*parts],cwd=root,check=True,text=True,stdout=subprocess.PIPE if capture else None).stdout

try:
    docker('build','-t',args.tools_image,'-f','server/scripts/account-tools.Dockerfile','server/scripts')
    bridge=[]
    if args.docker_caddy:
        docker('network','create',network,capture=True)
        bridge=['--network',network,'--network-alias','pocketbase']
    docker('create','--name',pb,*bridge,'-e','SHOPBANDIT_PUBLIC_URL=http://127.0.0.1:8080','-e','SHOPBANDIT_TRUSTED_PROXY_HEADER=X-Real-IP','-e','SMTP_HOST=127.0.0.1','-e','SMTP_PORT=1025','-e','SMTP_SENDER=test@example.com',args.image,capture=True)
    docker('cp',str(root/'server/scripts/test_hooks/account_fixture.js'),pb+':/pb/pb_migrations/1796599000_account_fixture.js')
    # PB 0.40.5 executes hook files by ranging a Go map, NOT filename order.
    # Register the test mutation and the unchanged production handlers in one
    # loader script, so the simulated commit always precedes the write lock.
    # This injection exists only in this disposable container, never the image.
    with tempfile.TemporaryDirectory(prefix='shopbandit-account-hooks-') as hooks_tmp:
        combined=pathlib.Path(hooks_tmp)/'account_pages.pb.js'
        original=pathlib.Path(hooks_tmp)/'original.pb.js'
        docker('cp',pb+':/pb/pb_hooks/account_pages.pb.js',str(original))
        fixture=(root/'server/scripts/test_hooks/000_account_stale.pb.js').read_text(encoding='utf-8')
        production=original.read_text(encoding='utf-8')
        combined.write_text(fixture+'\n'+production,encoding='utf-8')
        docker('cp',str(combined),pb+':/pb/pb_hooks/account_pages.pb.js')
    docker('start',pb,capture=True)
    with tempfile.TemporaryDirectory(prefix='shopbandit-account-') as tmp:
        config=pathlib.Path(tmp)/'Caddyfile'
        if args.docker_caddy:
            text=(root/'server/deploy/Caddyfile.docker').read_text(encoding='utf-8')
        else:
            text=(root/'server/deploy/Caddyfile').read_text(encoding='utf-8').replace('{$SHOPBANDIT_DOMAIN:shop.example.com}','http://127.0.0.1:8080').replace('{$SHOPBANDIT_PUSH_DOMAIN:push.example.com}','http://127.0.0.1:8081')
        config.write_text(text,encoding='utf-8')
        docker('run','--rm','--mount',f'type=bind,source={config},target=/etc/caddy/Caddyfile,readonly',args.caddy_image,'caddy','validate','--config','/etc/caddy/Caddyfile','--adapter','caddyfile')
        caddy_network=['--network',network,'--network-alias','caddy'] if args.docker_caddy else ['--network','container:'+pb]
        docker('run','-d','--name',caddy,*caddy_network,'--mount',f'type=bind,source={config},target=/etc/caddy/Caddyfile,readonly',args.caddy_image,capture=True)
        mode=['-e','SHOPBANDIT_DOCKER_CADDY=1'] if args.docker_caddy else []
        docker('run','--rm','--network','container:'+pb,*mode,'--mount',f'type=bind,source={root},target=/workspace,readonly',args.tools_image,'python3','/workspace/server/scripts/account-integration.py')
finally:
    # Only generated names from this invocation are removed, including their
    # anonymous data volumes. Do not print container logs with SMTP/token data.
    for name in (caddy,pb):subprocess.run(['docker','rm','-fv',name],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
    if args.docker_caddy:subprocess.run(['docker','network','rm',network],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
