import { Resend } from "resend";
import nodemailer from "nodemailer";
import { getConfig } from "./config";
import { ApiError } from "./api";

/** 日志里的邮箱只留首字符与域名，避免服务端日志沉淀完整地址（审计 F009 / F168） */
export const maskEmail = (e: string) => e.replace(/^(.)[^@]*(@.*)$/, "$1***$2");

/**
 * SMTP 配置（QQ 邮箱：smtp.qq.com:465，密码填「授权码」而不是登录密码）。
 * 四个变量齐全就优先用 SMTP 发信，否则退回 Resend。
 */
function smtpConfig() {
  const host = process.env.SMTP_HOST?.trim();
  const user = process.env.SMTP_USER?.trim();
  const pass = process.env.SMTP_PASS;
  if (!host || !user || !pass) return null;
  return {
    host,
    port: Number(process.env.SMTP_PORT || 465),
    // 465 走 SSL 直连；587 用 STARTTLS 时把 SMTP_SECURE 设为 false
    secure: (process.env.SMTP_SECURE ?? "true") !== "false",
    user,
    pass,
    // 发件地址默认用登录账号；QQ 只允许用它自己的地址发信
    from: process.env.SMTP_FROM?.trim() || user,
  };
}

/**
 * 发送验证码邮件：配置了 SMTP（如 QQ 邮箱）就用 SMTP，否则用 Resend；
 * 两者都没配时只在非生产环境把验证码返回给页面显示，生产环境一律拒绝发送——否则「开发模式」判定
 * 条件与生产漏配完全重合，任何人都能从接口响应里读到别人的验证码（审计 F001）。
 */
export async function sendOtpMail(to: string, code: string): Promise<{ delivered: boolean; devCode?: string }> {
  const siteName = await getConfig("site.name");
  const expire = await getConfig("otp.expire_minutes");
  // 正文里的站点地址：优先对外域名（SITE_HOST），避免邮件里出现 localhost
  const domain = process.env.SITE_HOST?.trim() || (await getConfig("site.domain"));
  const subject = `${siteName} 登录验证码`;
  const text = `你的 ${siteName}（${domain}）登录验证码是 ${code}，${expire} 分钟内有效。如果不是你本人操作，请忽略此邮件。`;
  const fromName = await getConfig("mail.from_name");

  const smtp = smtpConfig();
  if (smtp) {
    try {
      const transport = nodemailer.createTransport({
        host: smtp.host,
        port: smtp.port,
        secure: smtp.secure,
        auth: { user: smtp.user, pass: smtp.pass },
      });
      await transport.sendMail({ from: `${fromName} <${smtp.from}>`, to, subject, text });
      return { delivered: true };
    } catch (e) {
      console.error(`[mail] SMTP 发送失败 → ${maskEmail(to)}：${(e as Error).message}`);
      throw new ApiError(502, "验证码邮件发送失败，请稍后再试或换一个邮箱", "mail_failed");
    }
  }

  const key = process.env.RESEND_API_KEY;
  if (!key) {
    if (process.env.NODE_ENV === "production") {
      console.error(`[mail] 未配置 SMTP / RESEND_API_KEY，拒绝发送验证码 → ${maskEmail(to)}`);
      throw new ApiError(503, "邮件服务未配置，暂时无法登录，请稍后再试", "mail_unconfigured");
    }
    console.log(`[mail:dev] 验证码 ${code} → ${to}（${expire} 分钟内有效）`);
    return { delivered: false, devCode: code };
  }
  const resend = new Resend(key);
  const from = `${fromName} <${await getConfig("mail.from_address")}>`;
  // 验证码不放进主题：锁屏 / 列表的通知预览就能看到（审计 F172）
  const { error } = await resend.emails.send({ from, to, subject, text });
  // Resend SDK 不抛错，失败放在返回值的 error 里；发不出去要明确告诉用户，并把原因记到日志
  if (error) {
    console.error(`[mail] 发送失败 → ${maskEmail(to)}：${error.name} ${error.message}`);
    throw new ApiError(502, "验证码邮件发送失败，请稍后再试或换一个邮箱", "mail_failed");
  }
  return { delivered: true };
}
