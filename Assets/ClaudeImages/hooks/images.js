export function register(on) {
    on("ui.render", { component: "AssistantMessage" }, async ($, event, next) => {
        const reply = await next(event)
        if (event.surface !== "terminal" || event.props.isSummary) return reply

        const paths = new Set()
        let fenced = false
        for (const line of event.props.text.split("\n")) {
            const text = line.trim()
            if (/^(```|~~~)/.test(text)) fenced = !fenced
            if (fenced || !/\.png/i.test(text)) continue
            const path = text.match(/^!?\[[^\]]*\]\((.+)\)$/)?.[1] ?? text.replace(/^`(.*)`$/, "$1")
            if (/^\/(?!\/)[^\x00-\x1f]+\.png$/i.test(path) && !path.includes("/../")) paths.add(path)
            if (paths.size === 3) break
        }
        if (!paths.size) return reply

        const cwd = await $.session.cwd()
        const { Box, Image } = $.ui.resolve(event)
        const previews = []
        for (const file of paths) {
            if (!file.startsWith(cwd + "/") && !/^\/private\/tmp\/claude-\d+\/s\/[\w-]+\/scratchpad\//.test(file)) continue
            try {
                const stat = await $.fs.stat(file, { resolve: true })
                if (stat.kind !== "file" || stat.realPath !== file) continue
                const { base64 } = await $.fs.read(file, { as: "bytes", length: 24 })
                if (!base64.startsWith("iVBORw0KGgoAAAANSUhEU")) continue
                const header = new DataView(Uint8Array.fromBase64(base64).buffer)
                const width = header.getUint32(16), height = header.getUint32(20)
                if (!width || !height || width > 10000 || height > 10000) continue
                const scale = Math.min(60 / width, 40 / height, ((event.viewport?.columns ?? 80) - 4) / width)
                const columns = Math.max(1, Math.round(width * scale))
                const rows = Math.max(1, Math.round(height * scale / 2))
                previews.push(Image({ source: { file, format: "png" }, columns, rows, alt: " " }))
            } catch {
                continue
            }
        }
        return previews.length ? Box({ flexDirection: "column", children: [reply, ...previews] }) : reply
    })
}
