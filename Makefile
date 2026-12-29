install-local:
	mkdir -p "$(HOME)/.local/bin"
	ln -sfn "$(CURDIR)/termy" "$(HOME)/.local/bin/termy"
