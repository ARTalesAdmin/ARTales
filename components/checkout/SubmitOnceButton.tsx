"use client";

import type { ReactNode } from "react";
import { useFormStatus } from "react-dom";

type SubmitOnceButtonProps = {
  children: ReactNode;
  pendingLabel?: string;
  className?: string;
  disabled?: boolean;
  name?: string;
  value?: string;
};

export default function SubmitOnceButton({
  children,
  pendingLabel,
  className = "artales-button",
  disabled = false,
  name,
  value,
}: SubmitOnceButtonProps) {
  const { pending } = useFormStatus();
  const isDisabled = disabled || pending;

  return (
    <button className={className} type="submit" name={name} value={value} disabled={isDisabled} aria-disabled={isDisabled}>
      {pending ? pendingLabel ?? children : children}
    </button>
  );
}

