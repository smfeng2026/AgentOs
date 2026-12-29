"""Accept a cropped screenshot reply for a single pending CodeBuddy question."""

import base64
import binascii
from pathlib import Path
from tempfile import TemporaryDirectory

MAX_IMAGE_BYTES = 512 * 1024
MAX_REQUEST_BYTES = 3 * ((MAX_IMAGE_BYTES + 2) // 3 * 4) + 8192


class EvidenceError(ValueError):
    pass


def decode_reply(payload):
    if not isinstance(payload, dict):
        raise EvidenceError("消息格式不正确")
    session_id = payload.get("sessionId")
    decision_id = payload.get("decisionId")
    note = payload.get("text", "")
    screenshots = payload.get("screenshots", [])
    if not all(isinstance(value, str) and 0 < len(value) <= 256 for value in (session_id, decision_id)):
        raise EvidenceError("会话或问题 ID 无效")
    if not isinstance(note, str) or len(note) > 260:
        raise EvidenceError("说明不能超过 260 个字符")
    if not isinstance(screenshots, list) or len(screenshots) > 3:
        raise EvidenceError("最多可发送 3 张微信截图")
    if not note.strip() and not screenshots:
        raise EvidenceError("请填写回复或附上微信截图")
    images = []
    for encoded in screenshots:
        if not isinstance(encoded, str) or len(encoded) > (MAX_IMAGE_BYTES + 2) // 3 * 4:
            raise EvidenceError("截图超过 512 KiB")
        try:
            image = base64.b64decode(encoded, validate=True)
        except (ValueError, binascii.Error) as err:
            raise EvidenceError("截图编码无效") from err
        if len(image) > MAX_IMAGE_BYTES or not image.startswith(b"\xff\xd8\xff") or not image.endswith(b"\xff\xd9"):
            raise EvidenceError("截图必须是有效的 JPEG 数据")
        images.append(image)
    return (session_id, decision_id), note.strip(), images


def save_reply(directory, note, images):
    root = Path(directory)
    paths = []
    for index, image in enumerate(images, start=1):
        path = root / ("wechat-%d.jpg" % index)
        path.write_bytes(image)
        paths.append(str(path))
    attachment_text = "\n".join(paths)
    return ("手机提交了模拟微信截图。请先用 ViewImage 查看下面的 JPEG 凭证，"
            "以截图中的约定为准继续当前对账。\n"
            "截图路径：\n%s%s" % (attachment_text, "\n用户说明：" + note if note else ""))


def new_evidence_directory():
    return TemporaryDirectory(prefix="wb-wechat-evidence-")
