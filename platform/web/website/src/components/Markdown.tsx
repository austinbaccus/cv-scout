import ReactMarkdown from "react-markdown";
import remarkGfm from "remark-gfm";

/** One of the documents agents read. Links between documents point at files this site doesn't serve, so they become text. */
export function Markdown({ text }: { text: string }) {
  return (
    <div className="markdown">
      <ReactMarkdown
        remarkPlugins={[remarkGfm]}
        components={{
          a: ({ href, children }) =>
            href && /^https?:/.test(href) ? <a href={href} target="_blank" rel="noreferrer">{children}</a> : <>{children}</>,
          table: ({ children }) => <div className="markdown-table"><table>{children}</table></div>,
        }}
      >
        {text}
      </ReactMarkdown>
    </div>
  );
}
