import { Eye, FileText, X } from "lucide-react";
import { Modal } from "./elements";
import { documentText } from "./documents";
import type { ChatAttachment } from "./model";

const dataUrl = (blob: Blob) => new Promise<string>((resolve, reject) => {
  const reader = new FileReader();
  reader.onload = () => resolve(String(reader.result));
  reader.onerror = () => reject(Error("无法读取图片"));
  reader.readAsDataURL(blob);
});

async function imageAttachment(file: File): Promise<ChatAttachment> {
  if (file.size > 10 * 1024 * 1024) throw Error("单张图片不能超过 10 MiB");
  const previewUrl = URL.createObjectURL(file);
  try {
    const image = await new Promise<HTMLImageElement>((resolve, reject) => {
      const element = new Image();
      element.onload = () => resolve(element);
      element.onerror = () => reject(Error("图片格式无法读取"));
      element.src = previewUrl;
    });
    for (const maximum of [512, 384, 256, 192]) {
      const scale = Math.min(1, maximum / Math.max(image.naturalWidth, image.naturalHeight));
      const canvas = document.createElement("canvas");
      canvas.width = Math.max(1, Math.round(image.naturalWidth * scale));
      canvas.height = Math.max(1, Math.round(image.naturalHeight * scale));
      const context = canvas.getContext("2d");
      if (!context) throw Error("浏览器无法处理图片");
      context.fillStyle = "#ffffff";
      context.fillRect(0, 0, canvas.width, canvas.height);
      context.drawImage(image, 0, 0, canvas.width, canvas.height);
      for (const quality of [0.72, 0.58, 0.45]) {
        const blob = await new Promise<Blob | null>(resolve => canvas.toBlob(resolve, "image/jpeg", quality));
        if (!blob) continue;
        const compressed = await dataUrl(blob);
        if (compressed.length <= 12000) {
          return { id: crypto.randomUUID(), name: file.name, type: "image/jpeg", size: file.size, kind: "image", dataUrl: compressed, previewUrl };
        }
      }
    }
    throw Error("图片内容过于复杂，请缩小后重试");
  } catch (error) {
    URL.revokeObjectURL(previewUrl);
    throw error;
  }
}

export async function readChatAttachment(file: File): Promise<ChatAttachment> {
  if (file.name.length > 160) throw Error("文件名不能超过 160 个字符");
  const extension = file.name.split(".").pop()?.toLowerCase() || "";
  if (file.type.startsWith("image/") || ["png", "jpg", "jpeg", "webp"].includes(extension)) {
    if (!["png", "jpg", "jpeg", "webp"].includes(extension)) throw Error("图片仅支持 PNG、JPEG、WebP");
    return imageAttachment(file);
  }
  const parsed = (await documentText(file)).trim();
  if (!parsed) throw Error(`“${file.name}”没有可读取的文本，无法供 AI 参考`);
  return {
    id: crypto.randomUUID(),
    name: file.name,
    type: file.type || "application/octet-stream",
    size: file.size,
    kind: "document",
    content: parsed.slice(0, 8000),
    truncated: parsed.length > 8000,
  };
}

export const wireChatAttachments = (attachments: ChatAttachment[]) => attachments.map(attachment => ({
  id: attachment.id,
  name: attachment.name,
  type: attachment.type,
  size: attachment.size,
  kind: attachment.kind,
  content: attachment.content || "",
  dataUrl: attachment.dataUrl || "",
  truncated: !!attachment.truncated,
}));

export const formatFileSize = (size: number) => size >= 1024 * 1024
  ? `${(size / 1024 / 1024).toFixed(1)} MiB`
  : `${Math.max(1, Math.ceil(size / 1024))} KiB`;

export function AttachmentList({
  attachments,
  onPreview,
  onRemove,
}: {
  attachments: ChatAttachment[];
  onPreview: (attachment: ChatAttachment) => void;
  onRemove?: (attachment: ChatAttachment) => void;
}) {
  if (!attachments.length) return null;
  return <div className="attachment-list" aria-label="会话附件">
    {attachments.map(attachment => <div className="attachment-item" key={attachment.id}>
      <button type="button" className="attachment-card" aria-label={`预览${attachment.kind === "image" ? "图片" : "文件"} ${attachment.name}`} onClick={() => onPreview(attachment)}>
        {attachment.kind === "image" ? <img className="attachment-thumbnail" src={attachment.previewUrl || attachment.dataUrl} alt={attachment.name} /> : <span className="attachment-file-icon"><FileText /></span>}
        <span className="attachment-copy"><strong title={attachment.name}>{attachment.name}</strong><small>{attachment.kind === "image" ? "图片" : "文档"} · {formatFileSize(attachment.size)}{attachment.truncated ? " · 已截取" : ""}</small></span>
        <Eye className="attachment-open-icon" />
      </button>
      {onRemove && <button type="button" className="attachment-remove" aria-label={`移除附件 ${attachment.name}`} onClick={() => onRemove(attachment)}><X /></button>}
    </div>)}
  </div>;
}

export function AttachmentPreview({ attachment, close }: { attachment: ChatAttachment; close: () => void }) {
  return <Modal title={attachment.name} side={attachment.kind === "document"} close={close}>
    <div className={"attachment-preview " + attachment.kind}>
      <div className="attachment-preview-meta"><span>{attachment.kind === "image" ? "图片预览" : "文档解析预览"}</span><small>{formatFileSize(attachment.size)}{attachment.truncated ? " · 仅展示并提交前 8000 字符" : ""}</small></div>
      {attachment.kind === "image"
        ? <div className="attachment-image-stage"><img src={attachment.previewUrl || attachment.dataUrl} alt={attachment.name} /></div>
        : <pre>{attachment.content || "暂无可预览文本"}</pre>}
    </div>
  </Modal>;
}
