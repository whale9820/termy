#!/usr/bin/env python3
import json
import socket
import sys
from pathlib import Path

name = Path(sys.argv[0]).name
args = sys.argv[1:]
status = {"codex": ["login", "status"], "agy": ["login", "--status"], "grok": ["models"]}
if args == status.get(name):
    print({"codex": "Logged in using ChatGPT", "agy": "Signed in", "grok": "You are logged in"}[name])
    sys.exit()
if "auth" in args:
    print(json.dumps({"loggedIn": True, "authMethod": "claude.ai"}))
    sys.exit()
if "sessions" in args:
    sys.exit()


def send(message):
    print(json.dumps(message), flush=True)


def read():
    line = sys.stdin.readline()
    if not line:
        sys.exit()
    return json.loads(line)


def tool(path):
    with socket.socket(socket.AF_UNIX) as client:
        client.connect(path)
        with client.makefile("rw") as stream:
            stream.write(json.dumps({"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                     "params": {"name": "run_command", "arguments": {"command": "ls"}}}) + "\n")
            stream.flush()
            return json.loads(stream.readline())["result"]["content"][0]["text"]


def describe(content):
    return "+".join(part["text"] if part["type"] == "text" else part["type"] for part in content)


turns = 0
if name == "claude":
    path = json.loads(args[args.index("--mcp-config") + 1])["mcpServers"]["termy"]["args"][1]

    def user():
        message = read()
        send({"type": "user", "uuid": message["uuid"], "isReplay": True})
        return describe(message["message"]["content"])

    while True:
        question = user()
        turns += 1
        reply = f"{turns}|{question}"
        if question.endswith("go"):
            reply += "|" + tool(path) + "|" + user()
        send({"type": "stream_event", "event": {"type": "content_block_delta", "delta": {"type": "text_delta", "text": reply}}})
        send({"type": "result", "subtype": "success", "is_error": False, "result": reply})
elif name == "codex":
    while True:
        message = read()
        method, number = message.get("method"), message.get("id")
        if method == "thread/start":
            params = message["params"]
            assert params["isolatedDynamicTools"] and params["baseInstructions"] and params["developerInstructions"]
            assert params["sandbox"] == "read-only" and params["environments"] == []
            assert {"write_file", "edit_file", "run_command"} <= {tool["name"] for tool in params["dynamicTools"]}
        if method == "turn/start":
            turns += 1
            question = describe(message["params"]["input"])
            send({"id": number, "result": {"turn": {"id": f"t{turns}"}}})
            reply = f"{turns}|{question}"
            if question.endswith("go"):
                send({"id": 0, "method": "item/tool/call", "params": {"callId": "c", "tool": "run_command", "arguments": {"command": "ls"}}})
                steer = read()
                assert steer["method"] == "turn/steer" and steer["params"]["expectedTurnId"] == f"t{turns}"
                send({"id": steer["id"], "result": {"turnId": f"t{turns}"}})
                reply += "|" + read()["result"]["contentItems"][0]["text"] + "|" + describe(steer["params"]["input"])
            send({"method": "item/started", "params": {"item": {"type": "agentMessage"}}})
            send({"method": "item/agentMessage/delta", "params": {"delta": "partial"}})
            send({"method": "item/completed", "params": {"item": {"type": "agentMessage", "text": reply}}})
            send({"method": "turn/completed", "params": {"turn": {"id": f"t{turns}", "status": "completed"}}})
        elif number is not None:
            send({"id": number, "result": {"config": {}, "thread": {"id": "thread"}}})
else:
    path = ""

    def say(text):
        send({"method": "session/update", "params": {"sessionId": "s", "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": text}}}})

    while True:
        message = read()
        method, number, params = message["method"], message["id"], message.get("params", {})
        result = {}
        if method == "initialize":
            result = {"protocolVersion": 1, "agentInfo": {"version": "1.6.5"}}
        elif method == "session/new":
            path = params["mcpServers"][0]["args"][1]
            result = {"sessionId": "s"}
        elif method == "session/prompt":
            turns += 1
            question = describe(params["prompt"])
            reply = f"{turns}|{question}"
            if question.endswith("go"):
                output = tool(path)
                steer = read()
                if name == "grok":
                    assert steer["method"] == "_x.ai/interject"
                    send({"id": steer["id"], "result": {}})
                    send({"method": "_x.ai/session/steer_settled", "params": {"interjectionId": steer["params"]["interjectionId"], "state": "delivered"}})
                    reply += "|" + output + "|" + steer["params"]["text"]
                else:
                    send({"id": number, "result": {"stopReason": "end_turn"}})
                    number = steer["id"]
                    reply += "|" + output + "|" + describe(steer["params"]["prompt"])
            say(reply)
            result = {"stopReason": "end_turn"}
        send({"id": number, "result": result})
