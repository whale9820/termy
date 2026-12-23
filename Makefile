install-local:
	mkdir -p "$(HOME)/.local/bin"
	ln -sfn "$(CURDIR)/termy" "$(HOME)/.local/bin/termy"

install-acp:
	npm install --prefix "$(HOME)/.local/share/termy/acp" --ignore-scripts --omit=optional --no-fund --no-audit --save-exact @agentclientprotocol/codex-acp@2.14.1 @agentclientprotocol/claude-agent-acp@0.117.1
