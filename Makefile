# 本地在 macOS 上可直接 `make`；Windows 请把仓库推到 GitHub 用 Actions 云端编译
.PHONY: build clean

build:
	bash scripts/build.sh

clean:
	rm -f ZhiyaoESP.dylib build.err
