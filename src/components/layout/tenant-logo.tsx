import Image from "next/image";
import { isOptimizableImageUrl } from "@/lib/media/optimizable-image";

/**
 * Club logo with explicit intrinsic size (PERF-08). Storage-hosted raster
 * logos go through next/image (resized to the rendered size, AVIF/WebP);
 * SVGs and logos on other hosts keep a plain <img> with the same box.
 * `width` / `height` are the largest CSS box the logo is drawn in.
 */
export function TenantLogo({
  src,
  alt,
  width,
  height,
  className,
  priority = false,
}: {
  src: string;
  alt: string;
  width: number;
  height: number;
  className?: string;
  priority?: boolean;
}) {
  if (isOptimizableImageUrl(src)) {
    return <Image src={src} alt={alt} width={width} height={height} className={className} priority={priority} />;
  }
  return (
    // eslint-disable-next-line @next/next/no-img-element -- SVG or a host outside images.remotePatterns
    <img src={src} alt={alt} width={width} height={height} className={className} loading={priority ? "eager" : "lazy"} decoding="async" />
  );
}
