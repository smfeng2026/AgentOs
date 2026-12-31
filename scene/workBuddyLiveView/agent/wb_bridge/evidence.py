"""Validate and save attachments for a single pending CodeBuddy question."""

import base64
import binascii
from pathlib import Path
from tempfile import TemporaryDirectory

MAX_IMAGE_BYTES = 512 * 1024
MAX_DOCUMENT_BYTES = 2 * 1024 * 1024
MAX_ATTACHMENTS = 3
MAX_REQUEST_BYTES = MAX_ATTACHMENTS * ((MAX_IMAGE_BYTES + 2) // 3 * 4) + 8192
MAX_FILE_REQUEST_BYTES = MAX_ATTACHMENTS * ((MAX_DOCUMENT_BYTES + 2) // 3 * 4) + 8192


class EvidenceError(ValueError):
    pass


def decode_reply(payload):
    if not isinstance(payload, dict):
        raise EvidenceError("消息格式不正确")
    session_id = payload.get("sessionId")
    decision_id = payload.get("decisionId")
    note = payload.get("text", "")
    screenshots = payload.get("screenshots", [])
    documents = payload.get("documents", [])
    if not all(isinstance(value, str) and 0 < len(value) <= 256 for value in (session_id, decision_id)):
        raise EvidenceError("会话或问题 ID 无效")
    if not isinstance(note, str) or len(note) > 260:
        raise EvidenceError("说明不能超过 260 个字符")
    if not isinstance(screenshots, list) or not isinstance(documents, list):
        raise EvidenceError("附件格式不正确")
    if len(screenshots) + len(documents) > MAX_ATTACHMENTS:
        raise EvidenceError("最多可发送 3 份附件")
    if not note.strip() and not screenshots and not documents:
        raise EvidenceError("请填写回复或添加附件")
    images = []
    for encoded in screenshots:
        image = decode_attachment(encoded, MAX_IMAGE_BYTES, "图片")
        if not image.startswith(b"\xff\xd8\xff") or not image.endswith(b"\xff\xd9"):
            raise EvidenceError("图片必须是有效的 JPEG 数据")
        images.append(image)
    files = []
    for document in documents:
        if not isinstance(document, dict):
            raise EvidenceError("文件格式不正确")
        name = document.get("name")
        if (not isinstance(name, str) or not name.strip() or name in (".", "..")
                or len(name.encode("utf-8", errors="replace")) > 200 or "/" in name or "\\" in name
                or not name.isprintable()):
            raise EvidenceError("文件名无效")
        contents = decode_attachment(document.get("base64"), MAX_DOCUMENT_BYTES, "文件")
        files.append((name, contents))
    return (session_id, decision_id), note.strip(), images, files


def decode_attachment(encoded, limit, kind):
    if not isinstance(encoded, str) or len(encoded) > (limit + 2) // 3 * 4:
        raise EvidenceError(f"{kind}过大或格式不正确")
    try:
        data = base64.b64decode(encoded, validate=True)
    except (ValueError, binascii.Error) as err:
        raise EvidenceError(f"{kind}编码无效") from err
    if not 0 < len(data) <= limit:
        raise EvidenceError(f"{kind}为空或过大")
    return data


def save_reply(directory, note, images, documents):
    root = Path(directory)
    sections = ["手机提交了补充资料，请结合下列附件继续当前任务。"]
    if images:
        paths = []
        for index, contents in enumerate(images, start=1):
            path = root / f"wechat-{index}.jpg"
            path.write_bytes(contents)
            paths.append(str(path))
        sections.extend(["请用 ViewImage 查看图片：", *paths])
    if documents:
        paths = []
        for index, (name, contents) in enumerate(documents, start=1):
            path = root / f"{index}-{name}"
            path.write_bytes(contents)
            paths.append(str(path))
        sections.extend(["请读取下面的文件作为参考资料：", *paths])
    if note:
        sections.append("用户说明：" + note)
    return "\n".join(sections)


def new_evidence_directory():
    return TemporaryDirectory(prefix="wb-wechat-evidence-")
