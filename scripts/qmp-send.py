#!/usr/bin/env python3
"""Send a single QMP command over a Unix domain socket and print the JSON reply."""
import argparse
import json
import socket
import sys


def read_json_line(rfile):
    line = rfile.readline()
    if not line:
        raise RuntimeError('QMP socket closed unexpectedly')
    return json.loads(line.decode('utf-8'))


def send_json(sock, obj):
    payload = (json.dumps(obj) + '\n').encode('utf-8')
    sock.sendall(payload)


def main() -> int:
    parser = argparse.ArgumentParser(description='Send a QMP command to a running linux-lab VM.')
    parser.add_argument('socket_path', help='Path to QEMU Unix QMP socket')
    parser.add_argument('command', help='QMP command name or full JSON object')
    parser.add_argument('--args', dest='args_json', default='', help='Optional JSON object for QMP arguments')
    parser.add_argument('--timeout', type=float, default=15.0, help='Socket timeout in seconds')
    args = parser.parse_args()

    raw_cmd = args.command.strip()
    if raw_cmd.startswith('{'):
        req = json.loads(raw_cmd)
        if not isinstance(req, dict) or 'execute' not in req:
            raise SystemExit('QMP JSON object must contain an "execute" key.')
    else:
        req = {'execute': raw_cmd}
        if args.args_json.strip():
            parsed_args = json.loads(args.args_json)
            if not isinstance(parsed_args, dict):
                raise SystemExit('--qmp-args must be a JSON object.')
            req['arguments'] = parsed_args

    sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    sock.settimeout(args.timeout)
    try:
        sock.connect(args.socket_path)
        rfile = sock.makefile('rb')
        greeting = read_json_line(rfile)
        if 'QMP' not in greeting:
            raise RuntimeError(f'Unexpected QMP greeting: {greeting}')
        send_json(sock, {'execute': 'qmp_capabilities'})
        while True:
            cap = read_json_line(rfile)
            if 'event' in cap:
                continue
            if 'error' in cap:
                print(json.dumps(cap, indent=2), file=sys.stderr)
                return 1
            break
        send_json(sock, req)
        while True:
            reply = read_json_line(rfile)
            if 'event' in reply:
                continue
            print(json.dumps(reply, indent=2))
            return 1 if 'error' in reply else 0
    finally:
        sock.close()


if __name__ == '__main__':
    try:
        raise SystemExit(main())
    except (OSError, ValueError, RuntimeError) as exc:
        print(f'QMP error: {exc}', file=sys.stderr)
        raise SystemExit(1)
