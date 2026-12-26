export function platform(userAgent: string, touchPoints: number) {
  if (/Android/i.test(userAgent)) return 'android'
  if (/iPhone|iPad|iPod|Windows Phone/i.test(userAgent)) return
  if (/Windows NT/i.test(userAgent)) return 'windows'
  if (/Macintosh/i.test(userAgent) && touchPoints < 2) return 'mac'
}
