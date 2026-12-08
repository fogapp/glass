import type { ButtonHTMLAttributes, ReactNode } from "react";
import { Hint } from "@/fog-ui/fog/hint";
import { cn } from "@/lib/cn";

const SIZES = {
  sm: "p-1",
  md: "p-1.5",
  lg: "p-2.5",
} as const;

interface IconButtonProps extends Omit<ButtonHTMLAttributes<HTMLButtonElement>, "aria-label" | "title"> {
  /** What the button does, for the people who can't see the icon. Required. */
  label: string;
  /**
   * The hint shown on hover and focus: the label by default, so the icon is
   * never the only thing a sighted person has to go on. Shorter words when
   * the label carries context the row already shows; false for none.
   */
  tooltip?: ReactNode | false;
  size?: keyof typeof SIZES;
}

/** A button that is only an icon. The label is required, so none ships unnamed. */
export function IconButton({ label, tooltip, size = "md", type = "button", className, ...props }: IconButtonProps) {
  return (
    <Hint text={tooltip === undefined ? label : tooltip}>
      <button
        type={type}
        aria-label={label}
        className={cn(
          "inline-flex items-center justify-center rounded-[var(--radius-control)] text-muted transition-colors",
          "hover:bg-surface-raised hover:text-foreground disabled:pointer-events-none disabled:opacity-30",
          SIZES[size],
          className,
        )}
        {...props}
      />
    </Hint>
  );
}
