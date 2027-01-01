import { expect, test } from "claude-code/testing"

test("a local PNG appears once under the reply", async ($, on) => {
    const file = "/private/tmp/claude-123/s/456/scratchpad/example.png"
    on("session.cwd", () => ({ value: "/project" }))
    on("fs.stat", (_, { path }) => {
        expect(path).toBe(file)
        return { value: { kind: "file", size: 1024, mtimeMs: 1, isLink: false, realPath: path } }
    })
    on("fs.read", () => ({ value: { base64: "iVBORw0KGgoAAAANSUhEUgAAAeAAAAFA" } }))
    const text = [file, `![Example](${file})`, "/elsewhere/no.png", "```", "/project/code.png", "```"].join("\n")
    const tree = await $.ui.render({
        surface: "terminal", component: "AssistantMessage", requestId: "reply",
        props: { text, isFirstOfReply: true }
    })
    expect(tree.type).toBe("Box")
    expect(tree.children?.length).toBe(2)
    const image = tree.children?.[1]
    if (!image || typeof image === "string" || image.type !== "Image") throw Error("Missing image")
    expect(image.props.source).toEqual({ file, format: "png" })
    expect([image.props.columns, image.props.rows]).toEqual([60, 20])
})
